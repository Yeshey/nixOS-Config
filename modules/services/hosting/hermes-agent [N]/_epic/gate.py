"""Epic Free Games cron gate.

Runs as the Hermes cron pre-run script. Prints a single JSON line. The last
line is the Hermes wake gate: only ``{"wakeAgent": true, ...}`` wakes the agent.
Errors fail closed (wakeAgent false) without consuming/marking the window.
"""

from __future__ import annotations

import fcntl
import json
import os
import re
import tempfile
import urllib.request
from datetime import datetime, timezone
from pathlib import Path

DEFAULT_HERMES_HOME = "@HERMES_HOME@"
CONTROL_URL = "@CONTROL_URL@"
FEED_URL = (
    "https://store-site-backend-static.ak.epicgames.com/freeGamesPromotions"
    "?locale=en-US&country=US&allowCountries=US"
)
HOLIDAY_RE = re.compile(
    r"holiday\s*sale|holidaysale|mystery\s*game|mysterygame|winter\s*sale|festive|holiday\s*giveaway|12\s*days",
    re.IGNORECASE,
)

HERMES_HOME = Path(os.environ.get("HERMES_HOME") or DEFAULT_HERMES_HOME)
STATE_DIR = HERMES_HOME / "epic-free-games"
STATE_FILE = STATE_DIR / "state.json"
LOCK_FILE = STATE_DIR / "state.lock"


def now_utc() -> datetime:
    return datetime.now(timezone.utc)


def iso(dt: datetime) -> str:
    return dt.astimezone(timezone.utc).replace(microsecond=0).strftime("%Y-%m-%dT%H:%M:%SZ")


def parse_dt(value: object) -> datetime:
    text = str(value or "").strip()
    if text.endswith(("Z", "z")):
        text = text[:-1] + "+00:00"
    dt = datetime.fromisoformat(text)
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=timezone.utc)
    return dt.astimezone(timezone.utc)


def http_get_json(url: str, timeout: float) -> object:
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    req = urllib.request.Request(
        url,
        headers={
            "Accept": "application/json",
            "User-Agent": "hermes-epic-free-games/1.0",
        },
        method="GET",
    )
    with opener.open(req, timeout=timeout) as resp:
        if getattr(resp, "status", 200) != 200:
            raise RuntimeError(f"HTTP {resp.status} for {url}")
        raw = resp.read()
    return json.loads(raw.decode("utf-8"))


def public_offer(offer: dict) -> dict:
    return {k: v for k, v in offer.items() if not k.startswith("_")}


def make_offer(element: dict, start: datetime, end: datetime) -> dict:
    title = str(element.get("title") or "").strip()
    description = str(element.get("description") or "").strip()
    product_slug = str(element.get("productSlug") or "").strip()
    if product_slug in ("", "[]", "null", "None"):
        product_slug = ""
    url_slug = str(element.get("urlSlug") or "").strip()
    if url_slug in ("", "[]", "null", "None"):
        url_slug = ""
    slug = product_slug or url_slug
    store_url = (
        f"https://store.epicgames.com/en-US/p/{slug}"
        if slug
        else "https://store.epicgames.com/en-US/free-games"
    )
    haystack = " ".join([title, description, product_slug, url_slug])
    duration_hours = (end - start).total_seconds() / 3600.0
    is_daily = duration_hours <= 48.0
    return {
        "id": str(element.get("id") or ""),
        "title": title or "Unknown Epic free game",
        "description": description,
        "product_slug": product_slug,
        "url_slug": url_slug,
        "store_url": store_url,
        "start": iso(start),
        "end": iso(end),
        "duration_hours": round(duration_hours, 2),
        "daily_cadence": is_daily,
        "holiday": bool(HOLIDAY_RE.search(haystack)) or is_daily,
        "_start_dt": start,
        "_end_dt": end,
    }


def extract_offers(payload: object, now: datetime) -> tuple[list[dict], list[dict]]:
    if not isinstance(payload, dict):
        raise ValueError("Epic feed is not a JSON object")
    data = payload.get("data")
    catalog = data.get("Catalog") if isinstance(data, dict) else None
    store = catalog.get("searchStore") if isinstance(catalog, dict) else None
    elements = store.get("elements") if isinstance(store, dict) else None
    if not isinstance(elements, list):
        raise ValueError("Epic feed is missing data.Catalog.searchStore.elements")

    active: dict[tuple, dict] = {}
    upcoming: dict[tuple, dict] = {}
    for element in elements:
        if not isinstance(element, dict):
            continue
        promotions = element.get("promotions")
        if not isinstance(promotions, dict):
            continue
        groups = []
        for key in ("promotionalOffers", "upcomingPromotionalOffers"):
            value = promotions.get(key)
            if isinstance(value, list):
                groups.extend(value)
        for group in groups:
            if not isinstance(group, dict):
                continue
            entries = group.get("promotionalOffers")
            if not isinstance(entries, list):
                continue
            for promo in entries:
                if not isinstance(promo, dict):
                    continue
                discount = promo.get("discountSetting")
                if not isinstance(discount, dict):
                    continue
                discount_type = discount.get("discountType")
                if discount_type not in (None, "PERCENTAGE"):
                    continue
                try:
                    percentage = float(discount.get("discountPercentage"))
                except (TypeError, ValueError):
                    continue
                if percentage != 0:
                    continue
                try:
                    start = parse_dt(promo.get("startDate"))
                    end = parse_dt(promo.get("endDate"))
                except (TypeError, ValueError):
                    continue
                if end <= start:
                    continue
                offer = make_offer(element, start, end)
                key = (
                    offer["id"],
                    offer["product_slug"],
                    offer["url_slug"],
                    offer["start"],
                    offer["end"],
                )
                if start <= now < end:
                    active[key] = offer
                elif start > now and end > now:
                    upcoming[key] = offer

    def sorted_offers(values: dict[tuple, dict]) -> list[dict]:
        return sorted(
            values.values(),
            key=lambda o: (o["_start_dt"], o["title"], o["id"], o["product_slug"]),
        )

    return sorted_offers(active), sorted_offers(upcoming)


def load_state() -> dict:
    if not STATE_FILE.exists():
        return {"version": 1, "windows": {}}
    with STATE_FILE.open("r", encoding="utf-8") as fh:
        data = json.load(fh)
    if not isinstance(data, dict) or not isinstance(data.get("windows"), dict):
        raise ValueError("Epic state file is malformed")
    data.setdefault("version", 1)
    return data


def write_state(data: dict) -> None:
    STATE_DIR.mkdir(parents=True, exist_ok=True)
    fd, tmp_path = tempfile.mkstemp(prefix="state.", suffix=".tmp", dir=str(STATE_DIR))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(data, fh, indent=2, sort_keys=True)
            fh.write("\n")
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp_path, STATE_FILE)
    except BaseException:
        try:
            os.unlink(tmp_path)
        except OSError:
            pass
        raise


def emit(payload: dict) -> None:
    print(json.dumps(payload, separators=(",", ":"), sort_keys=True))


def control_status() -> dict:
    status = http_get_json(CONTROL_URL.rstrip("/") + "/status", timeout=5.0)
    if not isinstance(status, dict):
        raise ValueError("control /status did not return a JSON object")
    if not status.get("ok"):
        raise ValueError("control /status reported failure")
    return status


def build_holiday_info(active: list[dict], upcoming: list[dict]) -> dict:
    active_holiday = [o for o in active if o.get("holiday")]
    upcoming_holiday = [o for o in upcoming if o.get("holiday")]
    next_start = min((o["_start_dt"] for o in upcoming_holiday), default=None)
    next_drop = min(
        [o["_start_dt"] for o in upcoming] + [o["_end_dt"] for o in active],
        default=None,
    )
    return {
        "detected": bool(active_holiday or upcoming_holiday),
        "active": bool(active_holiday),
        "upcoming": bool(upcoming_holiday),
        "daily_cadence": any(o.get("daily_cadence") for o in active + upcoming),
        "next_start": iso(next_start) if next_start is not None else None,
        "next_drop": iso(next_drop) if next_drop is not None else None,
        "active_titles": [o["title"] for o in active_holiday],
        "upcoming_titles": [o["title"] for o in upcoming_holiday],
    }


def main() -> None:
    now = now_utc()
    try:
        feed = http_get_json(FEED_URL, timeout=20.0)
        active, upcoming = extract_offers(feed, now)
        if not active:
            emit({"wakeAgent": False, "reason": "no_active_free_offers", "checked_at": iso(now)})
            return

        status = control_status()
        if not status.get("gnome_active"):
            emit(
                {
                    "wakeAgent": False,
                    "reason": "no_active_gnome_session",
                    "checked_at": iso(now),
                    "control": {
                        "gnome_active": bool(status.get("gnome_active")),
                        "gnome_error": status.get("gnome_error"),
                        "brave_running": bool(status.get("brave_running")),
                        "brave_owned": bool(status.get("brave_owned")),
                        "cdp_ready": bool(status.get("cdp_ready")),
                    },
                }
            )
            return

        latest_start = max(o["_start_dt"] for o in active)
        window_id = iso(latest_start)
        window_end = max(o["_end_dt"] for o in active)
        holiday = build_holiday_info(active, upcoming)
        public_active = [public_offer(o) for o in active]
        public_upcoming = [public_offer(o) for o in upcoming[:12]]

        dry_run = os.environ.get("HERMES_EPIC_GATE_DRY_RUN", "").strip().lower() in ("1", "true", "yes")
        STATE_DIR.mkdir(parents=True, exist_ok=True)
        with LOCK_FILE.open("a+", encoding="utf-8") as lock_fh:
            fcntl.flock(lock_fh.fileno(), fcntl.LOCK_EX)
            try:
                state = load_state()
                existing = state["windows"].get(window_id)
                if isinstance(existing, dict):
                    emit(
                        {
                            "wakeAgent": False,
                            "reason": "window_already_processed",
                            "window_id": window_id,
                            "status": existing.get("status"),
                            "checked_at": iso(now),
                        }
                    )
                    return

                if not dry_run:
                    state["windows"][window_id] = {
                        "window_id": window_id,
                        "status": "attempted",
                        "window_start": window_id,
                        "window_end": iso(window_end),
                        "discovered_at": iso(now),
                        "attempted_at": iso(now),
                        "offers": public_active,
                        "holiday": holiday,
                    }
                    state["updated_at"] = iso(now)
                    state["last_checked_at"] = iso(now)
                    write_state(state)
            finally:
                fcntl.flock(lock_fh.fileno(), fcntl.LOCK_UN)

        context = {
            "wakeAgent": True,
            "event": "claim_epic_free_games",
            "generated_at": iso(now),
            "window_id": window_id,
            "window_start": window_id,
            "window_end": iso(window_end),
            "offers": public_active,
            "upcoming_offers": public_upcoming,
            "holiday": holiday,
            "control_url": CONTROL_URL.rstrip("/"),
            "control": {
                "gnome_active": bool(status.get("gnome_active")),
                "brave_running": bool(status.get("brave_running")),
                "brave_owned": bool(status.get("brave_owned")),
                "cdp_ready": bool(status.get("cdp_ready")),
            },
        }
        emit(context)
    except Exception as exc:  # fail closed without marking the window
        emit(
            {
                "wakeAgent": False,
                "reason": "gate_error",
                "error": f"{type(exc).__name__}: {str(exc)[:400]}",
                "checked_at": iso(now),
            }
        )


if __name__ == "__main__":
    main()
