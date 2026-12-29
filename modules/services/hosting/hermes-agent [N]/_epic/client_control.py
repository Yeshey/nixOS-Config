"""Hyrulecastle control daemon for Epic Free Games automation.

Listens on the host's Tailscale IP (restricted by firewall to skyloft only) and:
- GET  /status        -> checks whether the target user has an active GNOME graphical session,
                         whether Brave is running, whether CDP is ready, and whether this daemon
                         owns the running Brave instance.
- POST /brave/ensure  -> if Brave CDP is already up, reuses it without taking ownership;
                         otherwise launches the user's CDP-wrapped Brave inside their active
                         GNOME session via a transient user systemd unit and waits for CDP.
- POST /brave/release -> stops Brave ONLY if this daemon launched it; never closes a Brave
                         instance the user already had open.
"""

from __future__ import annotations

import json
import os
import pwd
import re
import signal
import socket
import subprocess
import threading
import time
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

LISTEN_HOST = os.environ["EPIC_CLIENT_LISTEN_HOST"]
LISTEN_PORT = int(os.environ.get("EPIC_CLIENT_LISTEN_PORT", "19223"))
TARGET_USER = os.environ.get("EPIC_CLIENT_USER", "yeshey")
CDP_PORT = int(os.environ.get("EPIC_CLIENT_CDP_PORT", "9222"))
BRAVE_UNIT = os.environ.get("EPIC_CLIENT_BRAVE_UNIT", "epic-free-games-brave.service")
RUN_DIR = Path(os.environ.get("RUNTIME_DIRECTORY") or "/run/epic-free-games-client")
OWNED_FILE = RUN_DIR / "owned"

BRAVE_LOCK = threading.Lock()


def user_info() -> tuple[int, Path]:
    entry = pwd.getpwnam(TARGET_USER)
    return entry.pw_uid, Path(entry.pw_dir)


def user_env(uid: int, home: Path) -> dict[str, str]:
    runtime_dir = f"/run/user/{uid}"
    return {
        "HOME": str(home),
        "USER": TARGET_USER,
        "LOGNAME": TARGET_USER,
        "XDG_RUNTIME_DIR": runtime_dir,
        "DBUS_SESSION_BUS_ADDRESS": f"unix:path={runtime_dir}/bus",
        "PATH": f"/etc/profiles/per-user/{TARGET_USER}/bin:/run/current-system/sw/bin",
    }


def run_as_user(args: list[str], timeout: float = 15.0) -> subprocess.CompletedProcess[str]:
    uid, home = user_info()
    env = user_env(uid, home)
    cmd = ["runuser", "-u", TARGET_USER, "--", "env"] + [f"{k}={v}" for k, v in env.items()] + args
    return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, check=False)


def cdp_ready(timeout: float = 1.5) -> bool:
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    req = urllib.request.Request(f"http://127.0.0.1:{CDP_PORT}/json/version", method="GET")
    try:
        with opener.open(req, timeout=timeout) as resp:
            if getattr(resp, "status", 0) != 200:
                return False
            payload = json.loads(resp.read().decode("utf-8"))
            return bool(isinstance(payload, dict) and payload.get("webSocketDebuggerUrl"))
    except Exception:
        return False


def brave_process_running(uid: int) -> bool:
    res = subprocess.run(
        ["pgrep", "-u", str(uid), "-f", "/opt/brave.com/brave/brave"],
        capture_output=True,
        text=True,
        timeout=5.0,
        check=False,
    )
    return res.returncode == 0


def brave_unit_active() -> bool:
    res = run_as_user(["systemctl", "--user", "is-active", "--quiet", BRAVE_UNIT], timeout=5.0)
    return res.returncode == 0


def read_proc_starttime(pid: int) -> str | None:
    try:
        raw = Path(f"/proc/{pid}/stat").read_text(encoding="utf-8", errors="replace")
        rparen = raw.rfind(")")
        if rparen < 0:
            return None
        fields = raw[rparen + 2 :].split()
        # Field 22 in /proc/<pid>/stat is index 19 after comm (field 2).
        return fields[19] if len(fields) > 19 else None
    except OSError:
        return None


def read_proc_scope_unit(pid: int) -> str | None:
    try:
        raw = Path(f"/proc/{pid}/cgroup").read_text(encoding="utf-8", errors="replace")
    except OSError:
        return None
    for line in raw.splitlines():
        m = re.search(r"/([^/]+\.scope)$", line.strip())
        if m:
            return m.group(1)
    return None


def find_brave_main_pid(uid: int) -> int | None:
    """Return the main Brave browser PID for `uid` (excluding helper/zygote/gpu children)."""
    candidates: list[tuple[int, int]] = []
    for entry in Path("/proc").iterdir():
        if not entry.name.isdigit():
            continue
        pid = int(entry.name)
        try:
            st = entry.stat()
            if st.st_uid != uid:
                continue
            cmdline = (entry / "cmdline").read_bytes().decode("utf-8", errors="replace").split("\0")
        except OSError:
            continue
        if not cmdline or "/opt/brave.com/brave/brave" not in cmdline[0]:
            continue
        if any(arg.startswith("--type=") for arg in cmdline[1:]):
            continue
        starttime = read_proc_starttime(pid)
        if starttime and starttime.isdigit():
            candidates.append((int(starttime), pid))
    if not candidates:
        return None
    candidates.sort()
    return candidates[0][1]


def load_owned() -> dict | None:
    if not OWNED_FILE.exists():
        return None
    try:
        raw = OWNED_FILE.read_text(encoding="utf-8").strip()
        if not raw:
            return None
        if raw.startswith("{"):
            data = json.loads(raw)
            return data if isinstance(data, dict) else None
        # Legacy marker ("1")
        return {"legacy": True}
    except Exception:
        return {"legacy": True}


def owned_process_alive(meta: dict) -> bool:
    pid = meta.get("pid")
    starttime = meta.get("starttime")
    if not isinstance(pid, int) or pid <= 0 or not isinstance(starttime, str) or not starttime:
        return False
    return read_proc_starttime(pid) == starttime


def is_owned() -> bool:
    meta = load_owned()
    if meta is None:
        return False
    if owned_process_alive(meta) or brave_unit_active():
        return True
    try:
        OWNED_FILE.unlink()
    except OSError:
        pass
    return False


def set_owned(value: bool, meta: dict | None = None) -> None:
    RUN_DIR.mkdir(parents=True, exist_ok=True)
    if value:
        payload = meta if isinstance(meta, dict) else {}
        OWNED_FILE.write_text(json.dumps(payload, sort_keys=True) + "\n", encoding="utf-8")
    else:
        try:
            OWNED_FILE.unlink()
        except FileNotFoundError:
            pass


def check_gnome_session() -> tuple[bool, str | None]:
    uid, _ = user_info()
    bus = Path(f"/run/user/{uid}/bus")
    if not bus.exists():
        return False, "user_dbus_not_running"

    res = subprocess.run(
        ["loginctl", "list-sessions", "--no-legend"],
        capture_output=True,
        text=True,
        timeout=5.0,
        check=False,
    )
    if res.returncode != 0:
        return False, f"loginctl_failed:{res.returncode}"

    found_active_graphical = False
    for line in res.stdout.splitlines():
        parts = line.split()
        if len(parts) < 3:
            continue
        session_id, session_uid, session_user = parts[0], parts[1], parts[2]
        if session_user != TARGET_USER and session_uid != str(uid):
            continue
        show = subprocess.run(
            [
                "loginctl",
                "show-session",
                session_id,
                "-p",
                "Active",
                "-p",
                "State",
                "-p",
                "Type",
                "-p",
                "Class",
                "-p",
                "LockedHint",
            ],
            capture_output=True,
            text=True,
            timeout=5.0,
            check=False,
        )
        if show.returncode != 0:
            continue
        props: dict[str, str] = {}
        for row in show.stdout.splitlines():
            if "=" in row:
                k, v = row.split("=", 1)
                props[k.strip()] = v.strip()
        if (
            props.get("Class") == "user"
            and props.get("Type") in ("wayland", "x11")
            and props.get("State") == "active"
            and props.get("Active") == "yes"
        ):
            found_active_graphical = True
            break

    if not found_active_graphical:
        return False, "no_active_graphical_session"

    env_res = run_as_user(["systemctl", "--user", "show-environment"], timeout=5.0)
    if env_res.returncode != 0:
        return False, "user_systemd_env_unavailable"

    env_keys = {line.split("=", 1)[0] for line in env_res.stdout.splitlines() if "=" in line}
    if "WAYLAND_DISPLAY" not in env_keys and "DISPLAY" not in env_keys:
        return False, "graphical_display_env_missing"

    return True, None


def find_brave_bin() -> str | None:
    candidates = [
        f"/etc/profiles/per-user/{TARGET_USER}/bin/brave",
        "/run/current-system/sw/bin/brave",
    ]
    for path in candidates:
        if os.path.isfile(path) and os.access(path, os.X_OK):
            return path
    return None


def status_payload() -> dict:
    uid, _ = user_info()
    gnome_active, gnome_error = check_gnome_session()
    ready = cdp_ready()
    running = ready or brave_process_running(uid)
    owned = is_owned()
    return {
        "ok": True,
        "gnome_active": gnome_active,
        "gnome_error": gnome_error,
        "brave_running": running,
        "brave_owned": owned,
        "cdp_ready": ready,
    }


def ensure_brave() -> tuple[int, dict]:
    with BRAVE_LOCK:
        uid, _ = user_info()
        gnome_active, gnome_error = check_gnome_session()
        if not gnome_active:
            return 409, {
                "ok": False,
                "error": gnome_error or "no_active_gnome_session",
                "gnome_active": False,
            }

        if cdp_ready():
            return 200, {
                "ok": True,
                "launched": False,
                "brave_owned": is_owned(),
                "cdp_ready": True,
            }

        if brave_process_running(uid):
            deadline = time.monotonic() + 10.0
            while time.monotonic() < deadline:
                if cdp_ready():
                    return 200, {
                        "ok": True,
                        "launched": False,
                        "brave_owned": is_owned(),
                        "cdp_ready": True,
                    }
                time.sleep(0.5)
            return 503, {
                "ok": False,
                "error": "brave_running_without_cdp",
                "brave_running": True,
                "cdp_ready": False,
            }

        brave_bin = find_brave_bin()
        if not brave_bin:
            return 500, {"ok": False, "error": "brave_binary_not_found"}

        # Clear any stale failed unit state before launching.
        run_as_user(["systemctl", "--user", "reset-failed", BRAVE_UNIT], timeout=5.0)
        launch = run_as_user(
            [
                "systemd-run",
                "--user",
                f"--unit={BRAVE_UNIT}",
                "--property=CollectMode=inactive-or-failed",
                "--property=KillMode=control-group",
                "--property=TimeoutStopSec=15s",
                "--",
                brave_bin,
                "--no-first-run",
                "--no-default-browser-check",
                "about:blank",
            ],
            timeout=15.0,
        )
        if launch.returncode != 0:
            return 500, {
                "ok": False,
                "error": "brave_launch_failed",
                "detail": (launch.stderr or launch.stdout).strip()[:400],
            }

        set_owned(True)
        deadline = time.monotonic() + 30.0
        while time.monotonic() < deadline:
            if cdp_ready():
                pid = find_brave_main_pid(uid)
                meta: dict[str, object] = {}
                if pid is not None:
                    meta["pid"] = pid
                    st = read_proc_starttime(pid)
                    if st:
                        meta["starttime"] = st
                    scope = read_proc_scope_unit(pid)
                    if scope:
                        meta["scope"] = scope
                set_owned(True, meta)
                return 200, {
                    "ok": True,
                    "launched": True,
                    "brave_owned": True,
                    "cdp_ready": True,
                }
            if not brave_unit_active() and not brave_process_running(uid):
                break
            time.sleep(0.5)

        run_as_user(["systemctl", "--user", "stop", BRAVE_UNIT], timeout=15.0)
        set_owned(False)
        return 504, {
            "ok": False,
            "error": "brave_cdp_timeout",
            "launched": False,
            "brave_owned": False,
            "cdp_ready": False,
        }


def release_brave() -> tuple[int, dict]:
    with BRAVE_LOCK:
        meta = load_owned()
        if meta is None or not (owned_process_alive(meta) or brave_unit_active()):
            set_owned(False)
            return 200, {
                "ok": True,
                "closed": False,
                "brave_owned": False,
                "reason": "not_owned",
            }

        # Brave/Chromium relocates itself into an app-org.chromium.Chromium-<pid>.scope
        # transient user scope, escaping epic-free-games-brave.service. Send graceful
        # SIGTERM to the verified main PID first, then stop both the service and scope.
        pid = meta.get("pid")
        scope = meta.get("scope")
        if owned_process_alive(meta) and isinstance(pid, int):
            scope = scope or read_proc_scope_unit(pid)
            try:
                os.kill(pid, signal.SIGTERM)
            except ProcessLookupError:
                pass
            deadline = time.monotonic() + 8.0
            while time.monotonic() < deadline and owned_process_alive(meta):
                time.sleep(0.25)

        run_as_user(["systemctl", "--user", "stop", BRAVE_UNIT], timeout=20.0)
        if isinstance(scope, str) and scope.endswith(".scope"):
            run_as_user(["systemctl", "--user", "stop", scope], timeout=15.0)

        if owned_process_alive(meta) and isinstance(pid, int):
            try:
                os.kill(pid, signal.SIGKILL)
            except ProcessLookupError:
                pass

        set_owned(False)
        return 200, {
            "ok": True,
            "closed": True,
            "brave_owned": False,
        }


class FreeBindHTTPServer(ThreadingHTTPServer):
    allow_reuse_address = True

    def server_bind(self) -> None:
        # Allow binding the Tailscale IP cleanly at boot before tailscaled assigns it.
        ip_freebind = getattr(socket, "IP_FREEBIND", 15)
        self.socket.setsockopt(socket.IPPROTO_IP, ip_freebind, 1)
        super().server_bind()


class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt: str, *args: object) -> None:
        pass

    def _send(self, code: int, payload: dict) -> None:
        raw = (json.dumps(payload, sort_keys=True) + "\n").encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def do_GET(self) -> None:
        path = self.path.split("?", 1)[0].rstrip("/") or "/"
        if path == "/status":
            try:
                self._send(200, status_payload())
            except Exception as exc:
                self._send(500, {"ok": False, "error": f"{type(exc).__name__}: {exc}"})
            return
        self._send(404, {"ok": False, "error": "not_found"})

    def do_POST(self) -> None:
        length = int(self.headers.get("Content-Length") or "0")
        if length > 0:
            self.rfile.read(min(length, 65536))
        path = self.path.split("?", 1)[0].rstrip("/") or "/"
        if path == "/brave/ensure":
            code, payload = ensure_brave()
            self._send(code, payload)
            return
        if path == "/brave/release":
            code, payload = release_brave()
            self._send(code, payload)
            return
        self._send(404, {"ok": False, "error": "not_found"})


def main() -> None:
    server = FreeBindHTTPServer((LISTEN_HOST, LISTEN_PORT), Handler)
    server.serve_forever()


if __name__ == "__main__":
    main()
