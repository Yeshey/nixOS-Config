"""Skyloft trigger daemon for Epic Free Games automation.

Listens on skyloft's Tailscale IP (restricted by nftables to hyrulecastle only).
When hyrulecastle advertises that the user logged into GNOME (or resumed from sleep)
via POST /trigger, this service locates any enabled Hermes cron job backed by
`epic-free-games-gate.py` (or named "Epic Free Games") and invokes `hermes cron run`
asynchronously. The gate script itself decides whether a free-game window is due.
"""

from __future__ import annotations

import json
import logging
import os
import socket
import subprocess
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
logger = logging.getLogger("epic-free-games-trigger")

LISTEN_HOST = os.environ["EPIC_TRIGGER_LISTEN_HOST"]
LISTEN_PORT = int(os.environ.get("EPIC_TRIGGER_LISTEN_PORT", "19224"))
HERMES_HOME = Path(os.environ.get("HERMES_HOME", "/var/lib/hermes/.hermes"))
AUTO_TRIGGER_MARKER = HERMES_HOME / "epic-free-games" / "auto-trigger.json"
HERMES_BIN = os.environ.get("HERMES_BIN", "hermes")
COOLDOWN_S = float(os.environ.get("EPIC_TRIGGER_COOLDOWN_S", "30"))

RUN_LOCK = threading.Lock()
LAST_TRIGGER_MONO = 0.0


def find_epic_job_ids() -> list[str]:
    jobs_file = HERMES_HOME / "cron" / "jobs.json"
    if not jobs_file.is_file():
        return []
    try:
        data = json.loads(jobs_file.read_text(encoding="utf-8"))
    except Exception as exc:
        logger.warning("Failed to read %s: %s", jobs_file, exc)
        return []

    jobs = data.get("jobs") if isinstance(data, dict) else data
    if not isinstance(jobs, list):
        return []

    matched: list[str] = []
    for job in jobs:
        if not isinstance(job, dict):
            continue
        if job.get("enabled", True) is False or job.get("state") in ("paused", "completed"):
            continue
        script = str(job.get("script") or "").strip()
        name = str(job.get("name") or "").strip().lower()
        if script.endswith("epic-free-games-gate.py") or name == "epic free games":
            jid = str(job.get("id") or "").strip()
            if jid:
                matched.append(jid)
    return matched


def _run_jobs(job_ids: list[str]) -> None:
    try:
        AUTO_TRIGGER_MARKER.parent.mkdir(parents=True, exist_ok=True)
        AUTO_TRIGGER_MARKER.write_text(
            json.dumps({"pid": os.getpid(), "started_at": time.time(), "job_ids": job_ids}) + "\n",
            encoding="utf-8",
        )
        for job_id in job_ids:
            logger.info("Triggering Hermes cron job %s", job_id)
            res = subprocess.run(
                [HERMES_BIN, "cron", "run", job_id],
                capture_output=True,
                text=True,
                timeout=600,
                check=False,
            )
            out = (res.stdout or "").strip()
            err = (res.stderr or "").strip()
            logger.info(
                "Job %s finished rc=%s stdout=%s stderr=%s",
                job_id,
                res.returncode,
                out[:300],
                err[:300],
            )
    except Exception as exc:
        logger.exception("Failed running epic cron jobs: %s", exc)
    finally:
        try:
            AUTO_TRIGGER_MARKER.unlink()
        except FileNotFoundError:
            pass
        RUN_LOCK.release()


class FreeBindHTTPServer(ThreadingHTTPServer):
    allow_reuse_address = True

    def server_bind(self) -> None:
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
        if path in ("/", "/health"):
            self._send(200, {"ok": True, "jobs": find_epic_job_ids()})
            return
        self._send(404, {"ok": False, "error": "not_found"})

    def do_POST(self) -> None:
        global LAST_TRIGGER_MONO
        length = int(self.headers.get("Content-Length") or "0")
        if length > 0:
            self.rfile.read(min(length, 65536))
        path = self.path.split("?", 1)[0].rstrip("/") or "/"
        if path != "/trigger":
            self._send(404, {"ok": False, "error": "not_found"})
            return

        job_ids = find_epic_job_ids()
        if not job_ids:
            self._send(200, {"ok": True, "triggered": False, "reason": "no_epic_cron_job"})
            return

        if not RUN_LOCK.acquire(blocking=False):
            self._send(202, {"ok": True, "triggered": False, "reason": "already_running", "job_ids": job_ids})
            return

        now = time.monotonic()
        if now - LAST_TRIGGER_MONO < COOLDOWN_S:
            RUN_LOCK.release()
            self._send(202, {"ok": True, "triggered": False, "reason": "cooldown", "job_ids": job_ids})
            return

        LAST_TRIGGER_MONO = now
        thread = threading.Thread(target=_run_jobs, args=(job_ids,), daemon=True)
        thread.start()
        self._send(202, {"ok": True, "triggered": True, "job_ids": job_ids})


def main() -> None:
    server = FreeBindHTTPServer((LISTEN_HOST, LISTEN_PORT), Handler)
    logger.info("Listening on %s:%s", LISTEN_HOST, LISTEN_PORT)
    server.serve_forever()


if __name__ == "__main__":
    main()
