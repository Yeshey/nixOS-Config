{
  flake.modules.nixos.omniroute =
    { pkgs, lib, config, ... }:
    let
      port = 20128;
      dataDir = "/var/lib/omniroute";

      # Declarative policy for dynamic OmniRoute combos ("best-intelligence" and "best-chat").
      # Zero hardcoded model IDs & zero extra API keys:
      # - Ranks live reachable free-tier models across LMArena's multi-subset HF dataset
      #   (text/coding, text/overall, webdev, agent), normalized independently per subset.
      # - Verifies real availability & TTFT from OmniRoute's SQLite call_logs plus a
      #   lightweight cached background prober with self-healing quarantine.
      # - Manages both combos with deterministic `priority` ordering & tight timeouts,
      #   and syncs normalized scores to OmniRoute's /api/intelligence/overrides (with pruning).
      freeProviders = [
        "cerebras"
        "cloudflare-playground"
        "duckduckgo-web"
        "gemini"
        "groq"
        "huggingface"
        "mistral"
        "muse-code"
        "nvidia"
        "ollama-cloud"
        "openrouter"
        "sambanova"
        "scaleway"
        "uncloseai"
      ];

      syncScript = pkgs.writers.writePython3 "omniroute-best-intelligence-sync" {
        flakeIgnore = [ "E501" "W503" ];
      } ''
        import argparse
        from concurrent.futures import ThreadPoolExecutor
        import hashlib
        import hmac
        import json
        import math
        import os
        import re
        import sqlite3
        import sys
        import time
        import urllib.error
        import urllib.parse
        import urllib.request

        BASE_URL = os.environ.get("OMNIROUTE_BASE_URL", "http://127.0.0.1:${toString port}")
        DATA_DIR = os.environ.get("DATA_DIR", "${dataDir}/data")
        CACHE_PATH = os.path.join(DATA_DIR, "combo-probe-cache.json")
        DB_PATH = os.path.join(DATA_DIR, "storage.sqlite")
        FREE_PROVIDERS = set(json.loads(os.environ.get("FREE_PROVIDERS_JSON", '${builtins.toJSON freeProviders}')))

        HF_FILTER_URL = "https://datasets-server.huggingface.co/filter"
        HF_DATASET = "lmarena-ai/leaderboard-dataset"
        MIN_VOTES = 100
        MAX_PROBE_CANDIDATES = 72
        MAX_PROBE_PER_PROVIDER = 8
        PROBE_TIMEOUT_S = 25
        HEALTHY_CACHE_TTL_S = 2 * 3600
        LIVE_OK_WINDOW_S = 2 * 3600
        CHAT_MAX_TTFT_MS = 6000
        MIN_MODELS = 2
        MAX_PER_PROVIDER = 3

        SUBSETS = {
            "text_coding": ("text", "coding", "rating", "rating_lower", "vote_count"),
            "text_overall": ("text", "overall", "rating", "rating_lower", "vote_count"),
            "webdev": ("webdev", "overall", "rating", "rating_lower", "vote_count"),
            "agent": ("agent", "overall", "score", "score_ci_lower", "session_count"),
        }
        INTEL_WEIGHTS = {"webdev": 0.40, "text_coding": 0.35, "text_overall": 0.15, "agent": 0.10}
        CHAT_WEIGHTS = {"text_overall": 0.50, "webdev": 0.30, "text_coding": 0.20}

        NON_CHAT_SUBSTRINGS = (
            "whisper", "transcribe", "embed", "lyria", "veo", "seedance",
            "image", "video", "voice", "sam-", "guard", "gliner", "tts",
            "ocr", "rerank", "moderation", "audio", "robotics", "nano-banana",
            "aqa", "deep-research", "computer-use", "translate", "cosmos",
            "ising", "clip", "starcoder", "toolcall", "decision", "shieldgemma",
            "bge-", "nemoretriever", "paligemma", "parse", "reward",
        )


        def http_json(url, method="GET", headers=None, payload=None, timeout=20, attempts=3):
            last_err = None
            req_headers = {"User-Agent": "omniroute-combo-sync/2.0"}
            if headers:
                req_headers.update(headers)
            data = None
            if payload is not None:
                data = json.dumps(payload).encode("utf-8")
                req_headers["Content-Type"] = "application/json"
            for attempt in range(1, attempts + 1):
                try:
                    req = urllib.request.Request(url, data=data, headers=req_headers, method=method)
                    with urllib.request.urlopen(req, timeout=timeout) as resp:
                        raw = resp.read().decode("utf-8", "replace")
                        return json.loads(raw) if raw.strip() else {}
                except Exception as exc:
                    last_err = exc
                    if attempt < attempts:
                        time.sleep(1.5 * attempt)
            raise RuntimeError(f"{method} {url} failed: {last_err}")


        def get_cli_token():
            mid = open("/etc/machine-id", "r", encoding="utf-8").read().strip().lower().encode("utf-8")
            salt_path = os.path.join(DATA_DIR, "cli-token-salt.json")
            salt = os.environ.get("OMNIROUTE_CLI_SALT", "").strip()
            if not salt:
                with open(salt_path, "r", encoding="utf-8") as fh:
                    salt = json.load(fh)["salt"]
            return hmac.new(mid, salt.encode("utf-8"), hashlib.sha256).hexdigest()


        def base_arena_slug(display_name):
            # Strip trailing parentheticals like (Max), (xHigh), (codex-harness)
            # without stripping architectural tokens (-flash, -mini, -lite, -pro).
            name = re.sub(r"\s*\([^)]*\)\s*$", "", display_name.strip())
            return re.sub(r"\s+", "-", name.strip().lower())


        def fetch_subset(cfg, category, val_col, low_col, count_col):
            raw_rows = []
            pub_date = None
            for offset in range(0, 600, 100):
                url = HF_FILTER_URL + "?" + urllib.parse.urlencode({
                    "dataset": HF_DATASET,
                    "config": cfg,
                    "split": "latest",
                    "where": f"\"category\"='{category}'",
                    "offset": offset,
                    "length": 100,
                })
                rows = http_json(url, timeout=25).get("rows") or []
                if not rows:
                    break
                for item in rows:
                    row = item.get("row") or {}
                    mname = row.get("model_name")
                    val = row.get(low_col)
                    if val is None:
                        val = row.get(val_col)
                    cnt = row.get(count_col)
                    if not mname or val is None:
                        continue
                    if cnt is not None and float(cnt) < MIN_VOTES:
                        continue
                    if not pub_date and row.get("leaderboard_publish_date"):
                        pub_date = str(row["leaderboard_publish_date"])
                    raw_rows.append((base_arena_slug(mname), float(val), mname))
                if len(rows) < 100:
                    break

            if not raw_rows:
                return {}, pub_date

            # Collapse effort variants to highest lower-bound score per base slug,
            # then map rank -> exp(-rank / 60) so scores are invariant to both
            # subset scale (ELO vs agent lift) and subset length (80 vs 300 models).
            best_by_slug = {}
            for slug, val, mname in raw_rows:
                if slug not in best_by_slug or val > best_by_slug[slug][0]:
                    best_by_slug[slug] = (val, mname)

            ranked = sorted(best_by_slug.items(), key=lambda kv: (-kv[1][0], kv[0]))
            norm = {slug: (math.exp(-idx / 60.0), mname) for idx, (slug, (_, mname)) in enumerate(ranked)}
            return norm, pub_date


        def canonical_model_id(model_str):
            bare = model_str.split("/")[-1]
            return re.sub(r":free$", "", bare, flags=re.IGNORECASE).lower().strip()


        def lookup_subset(bare, table):
            if bare in table:
                return table[bare]
            # Safe packaging/date normalization (never strips -flash/-mini/-lite/-pro)
            v1 = re.sub(r"-(it|instruct|fp8|bf16|exl3|preview|latest|free|rl)$", "", bare)
            v2 = re.sub(r"-(20\d{2}|0\d{3}|1\d{3}|2\d{3})(-[a-z0-9]+)?$", "", v1)
            v3 = re.sub(r"-1\.0$", "", v2)
            for cand in (v1, v2, v3, v1.replace(":", "-"), v2.replace(":", "-")):
                if cand and cand in table:
                    return table[cand]
            best = None
            best_len = 0
            for key, val in table.items():
                if len(key) >= 6 and (bare.startswith(key + "-") or bare.startswith(key + ".")):
                    if len(key) > best_len:
                        best, best_len = val, len(key)
            return best


        def blend_scores(hits, weights):
            num = 0.0
            den = 0.0
            for k, w in weights.items():
                if k in hits:
                    num += w * hits[k][0]
                    den += w
            return (num / den) if den > 0 else None


        def is_chat_capable(model_str, meta):
            lower = model_str.lower()
            if any(bad in lower for bad in NON_CHAT_SUBSTRINGS):
                return False
            out_mods = meta.get("output_modalities")
            if isinstance(out_mods, list) and out_mods and "text" not in out_mods:
                return False
            caps = meta.get("capabilities") or {}
            if caps.get("tool_calling") is False:
                return False
            ctx = meta.get("context_length") or meta.get("max_input_tokens")
            if isinstance(ctx, (int, float)) and 0 < ctx < 64000:
                return False
            return True


        def load_cache():
            try:
                with open(CACHE_PATH, "r", encoding="utf-8") as fh:
                    data = json.load(fh)
                    if isinstance(data, dict):
                        return data
            except Exception:
                pass
            return {"probes": {}, "overrides": {}}


        def save_cache(cache):
            tmp = CACHE_PATH + ".tmp"
            with open(tmp, "w", encoding="utf-8") as fh:
                json.dump(cache, fh, indent=2, sort_keys=True)
            os.replace(tmp, CACHE_PATH)


        def read_call_log_stats():
            stats = {}
            if not os.path.exists(DB_PATH):
                return stats
            con = sqlite3.connect(f"file:{DB_PATH}?mode=ro", uri=True, timeout=5)
            try:
                cur = con.cursor()
                rows = cur.execute(
                    """
                    SELECT provider, model,
                           sum(case when timestamp >= datetime('now', '-24 hours') then 1 else 0 end) as total_24h,
                           sum(case when timestamp >= datetime('now', '-24 hours') and status = 200 then 1 else 0 end) as ok_24h,
                           avg(case when timestamp >= datetime('now', '-24 hours') and status = 200 and ttft_ms > 0 then ttft_ms end) as avg_ttft_24h,
                           avg(case when status = 200 and ttft_ms > 0 then ttft_ms end) as avg_ttft_14d,
                           max(case when status = 200 then strftime('%s', timestamp) end) as last_ok_ts,
                           max(case when status != 200 then strftime('%s', timestamp) end) as last_err_ts,
                           sum(case when timestamp >= datetime('now', '-7 days') and status = 200 then 1 else 0 end) as ok_7d,
                           sum(case when timestamp >= datetime('now', '-7 days') and status IN (400, 422) then 1 else 0 end) as bad_req_7d,
                           sum(case when status = 200 then 1 else 0 end) as ok_14d
                    FROM call_logs
                    WHERE timestamp >= datetime('now', '-14 days')
                      AND status != 0
                      AND NOT (status = 499 AND COALESCE(duration, 0) < 7500)
                      AND model NOT IN ('connection-test', 'model-sync', 'best-intelligence', 'best-chat')
                      AND provider IS NOT NULL
                    GROUP BY provider, model
                    """
                ).fetchall()
                for prov, model, total_24h, ok_24h, avg_ttft_24h, avg_ttft_14d, last_ok_ts, last_err_ts, ok_7d, bad_req_7d, ok_14d in rows:
                    key = f"{prov}/{model}"
                    ttft = avg_ttft_24h if avg_ttft_24h is not None else avg_ttft_14d
                    stats[key] = {
                        "total": int(total_24h or 0),
                        "ok": int(ok_24h or 0),
                        "ttft_ms": float(ttft) if ttft is not None else None,
                        "last_ok_ts": int(last_ok_ts) if last_ok_ts else 0,
                        "last_err_ts": int(last_err_ts) if last_err_ts else 0,
                        "ok_7d": int(ok_7d or 0),
                        "bad_req_7d": int(bad_req_7d or 0),
                        "ok_14d": int(ok_14d or 0),
                    }
            finally:
                con.close()
            return stats


        def is_payload_incompatible(ls):
            return bool(ls and ls["bad_req_7d"] >= 3 and ls["ok_7d"] <= ls["bad_req_7d"])


        def model_matches_requested(requested_ms, returned_model):
            if not returned_model or returned_model.lower() == "keepalive":
                return True
            req = canonical_model_id(requested_ms)
            ret = canonical_model_id(returned_model)
            return req == ret or req in ret or ret in req


        def lookup_recent_error_status(model_str):
            if not os.path.exists(DB_PATH):
                return 502
            con = sqlite3.connect(f"file:{DB_PATH}?mode=ro", uri=True, timeout=5)
            try:
                row = con.execute(
                    """
                    SELECT status FROM call_logs
                    WHERE requested_model = ? AND status != 200
                      AND timestamp >= datetime('now', '-60 seconds')
                    ORDER BY timestamp DESC LIMIT 1
                    """,
                    (model_str,),
                ).fetchone()
                return int(row[0]) if row and row[0] else 502
            finally:
                con.close()


        def probe_model(model_str, api_key):
            headers = {
                "Content-Type": "application/json",
                "User-Agent": "omniroute-combo-sync/2.0",
                "x-omniroute-no-memory": "true",
                "X-OmniRoute-No-Cache": "true",
                "X-OmniRoute-Compression": "off",
            }
            if api_key:
                headers["Authorization"] = f"Bearer {api_key}"
            body = json.dumps({
                "model": model_str,
                "messages": [{"role": "user", "content": "Reply with ok"}],
                "max_tokens": 16,
                "stream": True,
            }).encode("utf-8")
            req = urllib.request.Request(
                f"{BASE_URL}/v1/chat/completions",
                data=body,
                headers=headers,
                method="POST",
            )
            t0 = time.monotonic()
            deadline = t0 + PROBE_TIMEOUT_S
            try:
                with urllib.request.urlopen(req, timeout=PROBE_TIMEOUT_S) as resp:
                    ctype = (resp.headers.get("Content-Type") or "").lower()
                    if "event-stream" in ctype:
                        ttft_ms = None
                        sock = getattr(getattr(resp, "fp", None), "raw", None)
                        sock = getattr(sock, "_sock", None)
                        while True:
                            remaining = deadline - time.monotonic()
                            if remaining <= 0:
                                if ttft_ms is not None:
                                    return True, 200, ttft_ms, None
                                return False, 504, None, f"probe deadline {PROBE_TIMEOUT_S}s exceeded"
                            if sock is not None:
                                sock.settimeout(max(0.1, remaining))
                            try:
                                raw_line = resp.readline()
                            except TimeoutError:
                                if ttft_ms is not None:
                                    return True, 200, ttft_ms, None
                                return False, 504, None, f"probe deadline {PROBE_TIMEOUT_S}s exceeded"
                            if not raw_line:
                                break
                            line = raw_line.decode("utf-8", "replace").strip()
                            if not line.startswith("data:"):
                                continue
                            payload = line[5:].strip()
                            if payload == "[DONE]":
                                break
                            try:
                                chunk = json.loads(payload)
                            except Exception:
                                continue
                            if chunk.get("error"):
                                return False, 502, None, str(chunk["error"])[:120]
                            ret_model = chunk.get("model")
                            if ret_model and not model_matches_requested(model_str, ret_model):
                                err_code = lookup_recent_error_status(model_str)
                                return False, err_code, None, f"silent fallback -> {ret_model} (upstream {err_code})"
                            choices = chunk.get("choices") or []
                            if choices and ttft_ms is None:
                                delta = choices[0].get("delta") or {}
                                if delta.get("content") or delta.get("reasoning_content") or delta.get("reasoning"):
                                    ttft_ms = round((time.monotonic() - t0) * 1000.0)
                                    # Drain briefly to [DONE] so OmniRoute logs 200 instead of 499
                                    deadline = min(deadline, time.monotonic() + 4.0)
                        if ttft_ms is not None:
                            return True, 200, ttft_ms, None
                        return False, 502, None, "empty stream"
                    raw = resp.read().decode("utf-8", "replace")
                    ttft_ms = round((time.monotonic() - t0) * 1000.0)
                    parsed = json.loads(raw) if raw.strip() else {}
                    if parsed.get("error"):
                        return False, 502, None, str(parsed["error"])[:120]
                    ret_model = parsed.get("model")
                    if ret_model and not model_matches_requested(model_str, ret_model):
                        err_code = lookup_recent_error_status(model_str)
                        return False, err_code, None, f"silent fallback -> {ret_model} (upstream {err_code})"
                    return True, 200, ttft_ms, None
            except urllib.error.HTTPError as exc:
                err_body = ""
                try:
                    err_body = exc.read().decode("utf-8", "replace")[:160]
                except Exception:
                    pass
                return False, exc.code, None, f"HTTP {exc.code}: {err_body}".strip()
            except Exception as exc:
                return False, 504, None, str(exc)[:160]


        def update_probe_entry(prev, ok, status, ttft_ms, err, now):
            prev = prev or {}
            if ok:
                return {
                    "ok": True,
                    "status": 200,
                    "ttft_ms": ttft_ms,
                    "checked_at": now,
                    "next_check_at": now + HEALTHY_CACHE_TTL_S,
                    "streak_429": 0,
                    "fail_streak": 0,
                    "err": None,
                }

            fail_streak = int(prev.get("fail_streak") or 0) + 1
            streak_429 = int(prev.get("streak_429") or 0) + (1 if status == 429 else 0)
            if status in (400, 402, 404, 422):
                # Hard dead / no credits / retired: 12h -> 24h quarantine
                cooldown = 12 * 3600 if fail_streak == 1 else 24 * 3600
            elif status == 429:
                # Transient 429s recover quickly; require 3 consecutive before multi-hour quarantine
                if streak_429 < 3:
                    cooldown = 30 * 60
                else:
                    cooldown = min(12 * 3600, 4 * 3600 * (streak_429 - 2))
            else:
                # 5xx / timeout: 1h -> 4h -> 12h backoff
                cooldown = min(12 * 3600, 3600 * (2 ** min(fail_streak - 1, 3)))

            return {
                "ok": False,
                "status": status,
                "ttft_ms": prev.get("ttft_ms"),
                "checked_at": now,
                "next_check_at": now + cooldown,
                "streak_429": streak_429 if status == 429 else 0,
                "fail_streak": fail_streak,
                "err": err,
            }


        def evaluate_health(candidates, live_stats, cache, api_key, skip_probes=False):
            now = int(time.time())
            probes = cache.setdefault("probes", {})
            to_probe = []

            for item in candidates:
                ms = item["ms"]
                ls = live_stats.get(ms)
                entry = probes.get(ms)

                # Recently proven healthy by real traffic -> reuse without probing
                if (
                    ls
                    and ls["ok"] >= 1
                    and (now - ls["last_ok_ts"]) <= LIVE_OK_WINDOW_S
                    and ls["last_ok_ts"] >= ls["last_err_ts"]
                ):
                    probes[ms] = {
                        "ok": True,
                        "status": 200,
                        "ttft_ms": ls["ttft_ms"] or (entry or {}).get("ttft_ms"),
                        "checked_at": now,
                        "next_check_at": now + HEALTHY_CACHE_TTL_S,
                        "streak_429": 0,
                        "fail_streak": 0,
                        "err": None,
                    }
                    continue

                # If real traffic failed AFTER our last cached healthy check, force a re-probe
                fresh_live_err = bool(
                    entry
                    and entry.get("ok")
                    and ls
                    and ls["last_err_ts"] > int(entry.get("checked_at") or 0)
                    and ls["last_err_ts"] > ls["last_ok_ts"]
                )
                if entry and not fresh_live_err and now < int(entry.get("next_check_at") or 0):
                    continue

                if not skip_probes:
                    to_probe.append(ms)

            if to_probe:
                print(f"Probing {len(to_probe)} candidate models (timeout={PROBE_TIMEOUT_S}s)...", flush=True)
                with ThreadPoolExecutor(max_workers=8) as pool:
                    futs = {pool.submit(probe_model, ms, api_key): ms for ms in to_probe}
                    for fut, ms in futs.items():
                        ok, status, ttft_ms, err = fut.result()
                        probes[ms] = update_probe_entry(probes.get(ms), ok, status, ttft_ms, err, now)
                        tag = f"OK {ttft_ms}ms" if ok else f"FAIL({status}) {err}"
                        print(f"  [PROBE] {ms:48s} -> {tag}", flush=True)

            # Prune cache entries for models no longer in candidate pool
            active_ms = {item["ms"] for item in candidates}
            for stale in [k for k in list(probes.keys()) if k not in active_ms]:
                if now - int(probes[stale].get("checked_at") or 0) > 7 * 86400:
                    del probes[stale]

            healthy = []
            for item in candidates:
                ms = item["ms"]
                entry = probes.get(ms)
                ls = live_stats.get(ms)
                if is_payload_incompatible(ls):
                    continue
                probe_ok = bool(entry and entry.get("ok"))
                live_ok = int(ls["ok"]) if ls else 0
                live_total = int(ls["total"]) if ls else 0

                # Literally never working right now (probe failed & 0 successes in 24h) -> quarantined
                if not probe_ok and live_ok == 0:
                    continue

                # Bayesian-smoothed trust [0..1]: prevents a 1-probe model from outranking
                # a battle-tested workhorse, while keeping 20%-50% models considered.
                trust = (live_ok + (2.0 if probe_ok else 0.0)) / float(live_total + 3.0)
                if trust < 0.15:
                    continue

                ttft = (ls["ttft_ms"] if ls and ls.get("ttft_ms") else None) or (entry or {}).get("ttft_ms") or 5000.0
                enriched = dict(item)
                enriched["ttft_ms"] = float(ttft)
                enriched["trust"] = float(trust)
                enriched["probe_ok"] = probe_ok
                enriched["live_ok"] = live_ok
                enriched["live_total"] = live_total
                healthy.append(enriched)
            return healthy


        def select_with_provider_cap(items, max_models, max_per_provider=MAX_PER_PROVIDER):
            selected = []
            per_prov = {}
            for item in items:
                prov = item["prov"]
                if per_prov.get(prov, 0) >= max_per_provider:
                    continue
                per_prov[prov] = per_prov.get(prov, 0) + 1
                selected.append(item)
                if len(selected) >= max_models:
                    break
            return selected


        def select_interleaved(items, max_models, max_per_provider):
            # Round-robin by provider so top slots span distinct providers
            buckets = {}
            order = []
            for item in items:
                prov = item["prov"]
                if prov not in buckets:
                    buckets[prov] = []
                    order.append(prov)
                if len(buckets[prov]) < max_per_provider:
                    buckets[prov].append(item)
            selected = []
            for rnd in range(max_per_provider):
                for prov in order:
                    if rnd < len(buckets[prov]):
                        selected.append(buckets[prov][rnd])
                        if len(selected) >= max_models:
                            return selected
            return selected


        def upsert_combo(existing_combos, cli_headers, name, display_name, models, desc, target_timeout_ms, combo_timeout_ms, dry_run):
            desired_cfg = {
                "targetTimeoutMs": target_timeout_ms,
                "comboTimeoutMs": combo_timeout_ms,
                "maxRetries": 0,
                "failoverBeforeRetry": True,
            }
            existing = next((c for c in existing_combos if c.get("name") == name), None)
            if existing:
                cur_models = [(m if isinstance(m, str) else m.get("model")) for m in (existing.get("models") or [])]
                cur_cfg = existing.get("config") or {}
                cfg_matches = (
                    existing.get("strategy") == "priority"
                    and existing.get("context_cache_protection") is True
                    and all(cur_cfg.get(k) == v for k, v in desired_cfg.items())
                )
                if cur_models == models and cfg_matches:
                    print(f"[NOOP] '{name}' already matches ({len(models)} models, priority, cache-pin, {target_timeout_ms}/{combo_timeout_ms}ms).")
                    return
                if dry_run:
                    print(f"[DRY-RUN] Would update '{name}' -> {len(models)} models (priority, cache-pin, {target_timeout_ms}/{combo_timeout_ms}ms).")
                    return
                http_json(
                    f"{BASE_URL}/api/combos/{existing['id']}",
                    method="PATCH",
                    headers=cli_headers,
                    payload={
                        "displayName": display_name,
                        "strategy": "priority",
                        "context_cache_protection": True,
                        "models": models,
                        "description": desc,
                        "config": desired_cfg,
                    },
                )
                print(f"[UPDATED] '{name}' ({existing['id']}) -> {len(models)} models.")
            else:
                if dry_run:
                    print(f"[DRY-RUN] Would create '{name}' -> {len(models)} models (priority, cache-pin, {target_timeout_ms}/{combo_timeout_ms}ms).")
                    return
                http_json(
                    f"{BASE_URL}/api/combos",
                    method="POST",
                    headers=cli_headers,
                    payload={
                        "name": name,
                        "displayName": display_name,
                        "strategy": "priority",
                        "context_cache_protection": True,
                        "models": models,
                        "description": desc,
                        "config": desired_cfg,
                    },
                )
                print(f"[CREATED] '{name}' -> {len(models)} models.")


        def sync_overrides(scored_candidates, cache, cli_headers, dry_run):
            # Map base model ID -> highest normalized [0.40, 0.98] score per category
            desired = {}
            for item in scored_candidates:
                if not item.get("ranked"):
                    continue
                base_id = canonical_model_id(item["ms"])
                for cat, raw_score in (("coding", item["intel"]), ("default", item["chat"])):
                    if raw_score is None:
                        continue
                    score = round(0.40 + 0.58 * max(0.0, min(1.0, raw_score)), 4)
                    key = f"{base_id}::{cat}"
                    if key not in desired or score > desired[key]:
                        desired[key] = score

            prev = cache.get("overrides") or {}
            to_set = {k: v for k, v in desired.items() if prev.get(k) != v}
            to_del = [k for k in prev.keys() if k not in desired]

            if dry_run:
                print(f"[DRY-RUN] Intelligence overrides: +{len(to_set)} upsert, -{len(to_del)} prune.")
                return

            for key, score in to_set.items():
                model_id, cat = key.rsplit("::", 1)
                http_json(
                    f"{BASE_URL}/api/intelligence/overrides",
                    method="POST",
                    headers=cli_headers,
                    payload={"model": model_id, "category": cat, "score": score},
                )
            for key in to_del:
                model_id, cat = key.rsplit("::", 1)
                qs = urllib.parse.urlencode({"model": model_id, "category": cat})
                try:
                    http_json(
                        f"{BASE_URL}/api/intelligence/overrides?{qs}",
                        method="DELETE",
                        headers=cli_headers,
                        attempts=1,
                    )
                except Exception as exc:
                    print(f"[WARN] Failed to prune override {key}: {exc}", file=sys.stderr)

            cache["overrides"] = desired
            if to_set or to_del:
                print(f"[OVERRIDES] Upserted {len(to_set)}, pruned {len(to_del)} (total {len(desired)}).")


        def main():
            parser = argparse.ArgumentParser(description="Sync OmniRoute best-intelligence & best-chat combos")
            parser.add_argument("--dry-run", action="store_true", help="Print plan without mutating OmniRoute or cache")
            parser.add_argument("--skip-probes", action="store_true", help="Use cached probes + call_logs only")
            args = parser.parse_args()

            api_key = os.environ.get("OMNIROUTE_API_KEY", "").strip()
            auth = {"Authorization": f"Bearer {api_key}"} if api_key else {}
            cli_headers = {"x-omniroute-cli-token": get_cli_token()}

            # 1. Discover live reachable free-tier models from OmniRoute
            free_cands = http_json(f"{BASE_URL}/api/v1/auto-combo/coding:free/candidates", headers=auth)
            all_cands = http_json(f"{BASE_URL}/api/v1/auto-combo/coding/candidates", headers=auth)
            models_resp = http_json(f"{BASE_URL}/api/v1/models", headers=auth)
            meta_by_id = {m["id"]: m for m in (models_resp.get("data") or []) if m.get("id")}

            eligible = {}
            for src_is_strict_free, payload in ((True, free_cands), (False, all_cands)):
                for cand in payload.get("candidates") or []:
                    ms = cand.get("modelStr")
                    prov = (cand.get("provider") or "").lower()
                    if not ms or cand.get("excluded") or not cand.get("reachable", True):
                        continue
                    if not src_is_strict_free:
                        if prov not in FREE_PROVIDERS:
                            continue
                        if prov == "openrouter" and not ms.lower().endswith(":free"):
                            continue
                    if ms not in eligible:
                        eligible[ms] = prov

            # 2. Fetch and independently normalize LMArena subsets
            tables = {}
            dates = []
            for key, (cfg, cat, vcol, lcol, ccol) in SUBSETS.items():
                tbl, pub = fetch_subset(cfg, cat, vcol, lcol, ccol)
                tables[key] = tbl
                if pub:
                    dates.append(pub)
            if not tables.get("webdev") and not tables.get("text_coding"):
                raise RuntimeError("LMArena leaderboards returned empty results")
            latest_date = max(dates) if dates else "latest"

            # 3. Load cache & live stats BEFORE building the probe pool so quarantined
            #    dead models don't starve healthy backups of per-provider probe slots.
            cache = load_cache()
            live_stats = read_call_log_stats()
            probes_cache = cache.get("probes") or {}
            now = int(time.time())

            scored = []
            for ms, prov in eligible.items():
                if not is_chat_capable(ms, meta_by_id.get(ms, {})):
                    continue
                ls = live_stats.get(ms)
                bare = canonical_model_id(ms)
                hits = {}
                for skey, tbl in tables.items():
                    hit = lookup_subset(bare, tbl)
                    if hit:
                        hits[skey] = hit
                if hits:
                    intel = blend_scores(hits, INTEL_WEIGHTS)
                    chat = blend_scores(hits, CHAT_WEIGHTS)
                    if intel is None:
                        continue
                    ranked = True
                    sources = sorted(hits.keys())
                else:
                    # Keep unranked chat-capable models (e.g. fast nemotron/flint/cerebras)
                    # with a modest baseline so best-chat always has fast fallbacks.
                    intel = 0.18
                    chat = 0.22
                    ranked = False
                    sources = ["unranked"]
                scored.append({
                    "ms": ms,
                    "prov": prov,
                    "intel": intel,
                    "chat": chat if chat is not None else intel,
                    "ranked": ranked,
                    "sources": sources,
                    "proven": bool(ls and ls["ok_14d"] >= 3),
                })

            # Active pool excludes payload-incompatible models and currently quarantined dead models
            active_for_probe = []
            for item in scored:
                ms = item["ms"]
                ls = live_stats.get(ms)
                if is_payload_incompatible(ls):
                    continue
                entry = probes_cache.get(ms)
                if entry and not entry.get("ok") and now < int(entry.get("next_check_at") or 0):
                    # Keep if it had live successes in 24h (so evaluate_health still considers it)
                    if not (ls and ls["ok"] > 0):
                        continue
                active_for_probe.append(item)

            active_for_probe.sort(
                key=lambda x: (-(x["intel"] + (0.35 if x["proven"] else 0.0)), x["ms"])
            )
            pool = select_interleaved(
                active_for_probe,
                max_models=MAX_PROBE_CANDIDATES,
                max_per_provider=MAX_PROBE_PER_PROVIDER,
            )

            # 4. Verify live health & TTFT via SQLite call_logs + cached background prober
            healthy = evaluate_health(pool, live_stats, cache, api_key, skip_probes=args.skip_probes)

            if not args.dry_run:
                save_cache(cache)

            # 5. Rank best-intelligence (LMArena-ranked intelligence scaled smoothly by trust)
            intel_pool = [x for x in healthy if x.get("ranked")]
            if len(intel_pool) < MIN_MODELS:
                intel_pool = list(healthy)
            for x in intel_pool:
                timeout_factor = 0.85 if x["ttft_ms"] > 25000 else 1.0
                x["intel_rank"] = x["intel"] * (0.45 + 0.55 * x["trust"]) * timeout_factor
            intel_ranked = sorted(intel_pool, key=lambda x: (-x["intel_rank"], x["ttft_ms"], x["ms"]))
            intel_selected = select_with_provider_cap(intel_ranked, max_models=15, max_per_provider=MAX_PER_PROVIDER)

            # 6. Rank best-chat (fast & reliable first, diversified across providers)
            def is_chat_reliable(x, max_ttft):
                # Keep Gemini out of primary tiers (Hermes tool-schema quirk & quota preservation);
                # lower-tier Gemini models are appended strictly as a last resort below.
                if x["prov"] == "gemini":
                    return False
                if not x.get("probe_ok") or x["ttft_ms"] > max_ttft or x["trust"] < 0.60:
                    return False
                if x["live_total"] >= 3 and (x["live_ok"] / float(x["live_total"])) < 0.65:
                    return False
                return True

            def compute_chat_rank(x):
                speed = 1.0 / (1.0 + x["ttft_ms"] / 2500.0)
                tiny_pen = 0.10 if any(t in x["ms"].lower() for t in ("nano", "-1.7b", "-3b", "-4b", "-7b")) else 0.0
                return 0.55 * x["chat"] + 0.20 * speed + 0.25 * x["trust"] - tiny_pen

            chat_eligible = [x for x in healthy if is_chat_reliable(x, CHAT_MAX_TTFT_MS)]
            if len(chat_eligible) < MIN_MODELS:
                chat_eligible = [x for x in healthy if is_chat_reliable(x, 10000)]
            for x in chat_eligible:
                x["chat_rank"] = compute_chat_rank(x)

            # Tier 1: LMArena-ranked smart fast non-Gemini models; Tier 2: unranked fast fallbacks
            chat_t1 = sorted([x for x in chat_eligible if x.get("ranked")], key=lambda x: (-x["chat_rank"], x["ttft_ms"], x["ms"]))
            chat_t2 = sorted([x for x in chat_eligible if not x.get("ranked")], key=lambda x: (-x["chat_rank"], x["ttft_ms"], x["ms"]))
            chat_selected = select_interleaved(chat_t1, max_models=10, max_per_provider=2)
            t1_ids = {x["ms"] for x in chat_selected}
            chat_selected += select_interleaved(
                [x for x in chat_t2 if x["ms"] not in t1_ids],
                max_models=max(0, 12 - len(chat_selected)),
                max_per_provider=2,
            )

            # Tier 3 (last resort): Gemini models after all other providers fail,
            # skipping the top 2 ranked healthy Gemini models (start from the 3rd-best down).
            # Unranked Gemini models are only allowed if explicitly lower-tier (flash-lite / gemma)
            # so unranked flagship aliases (e.g. gemini-4-helium, gemini-pro-latest) never slip in.
            gemini_ranked = sorted(
                [x for x in healthy if x["prov"] == "gemini" and x.get("ranked")],
                key=lambda x: (-x["intel"], -x["chat"], x["ttft_ms"], x["ms"]),
            )
            gemini_unranked_lite = sorted(
                [
                    x for x in healthy
                    if x["prov"] == "gemini"
                    and not x.get("ranked")
                    and any(t in x["ms"].lower() for t in ("flash-lite", "gemma"))
                ],
                key=lambda x: (x["ttft_ms"], x["ms"]),
            )
            gemini_fallback = [
                x for x in (gemini_ranked[2:] + gemini_unranked_lite)
                if x.get("probe_ok") and x["ttft_ms"] <= 10000
            ]
            for x in gemini_fallback:
                x["chat_rank"] = compute_chat_rank(x)
                x["last_resort"] = True
            chat_selected += gemini_fallback

            print(f"\n=== best-intelligence (snapshot {latest_date}, {len(intel_selected)} healthy/{len(pool)} checked) ===")
            for idx, x in enumerate(intel_selected, 1):
                print(f"  {idx:2d}. rank={x['intel_rank']:.3f} (intel={x['intel']:.3f}, trust={x['trust']:.0%})  ttft={x['ttft_ms']:5.0f}ms  {x['ms']:44s}  [{','.join(x['sources'])}]")

            print(f"\n=== best-chat (TTFT <= {CHAT_MAX_TTFT_MS}ms, {len(chat_selected)} healthy, provider-interleaved + Gemini last-resort) ===")
            for idx, x in enumerate(chat_selected, 1):
                tag = "  [last-resort]" if x.get("last_resort") else ""
                print(f"  {idx:2d}. score={x['chat_rank']:.3f} (chat={x['chat']:.3f}, trust={x['trust']:.0%})  ttft={x['ttft_ms']:5.0f}ms  {x['ms']}{tag}")

            # 7. Push combos + intelligence overrides
            combos_resp = http_json(f"{BASE_URL}/api/combos", headers=cli_headers)
            existing_combos = combos_resp.get("combos") if isinstance(combos_resp, dict) else combos_resp
            if not isinstance(existing_combos, list):
                raise RuntimeError(f"Unexpected /api/combos shape: {type(combos_resp).__name__}")

            if len(intel_selected) >= MIN_MODELS:
                upsert_combo(
                    existing_combos,
                    cli_headers,
                    name="best-intelligence",
                    display_name="Best Intelligence",
                    models=[x["ms"] for x in intel_selected],
                    desc=f"Auto-synced verified-healthy top models from LMArena multi-subset ({latest_date}, {len(intel_selected)} models).",
                    target_timeout_ms=25000,
                    combo_timeout_ms=60000,
                    dry_run=args.dry_run,
                )
            else:
                print(f"[WARN] Only {len(intel_selected)} healthy models for best-intelligence; skipping update.", file=sys.stderr)

            if len(chat_selected) >= MIN_MODELS:
                upsert_combo(
                    existing_combos,
                    cli_headers,
                    name="best-chat",
                    display_name="Best Chat",
                    models=[x["ms"] for x in chat_selected],
                    desc=f"Auto-synced fast & reliable multi-provider chat models with lower-tier Gemini last-resort fallback (TTFT <= {CHAT_MAX_TTFT_MS // 1000}s, LMArena {latest_date}, {len(chat_selected)} models).",
                    target_timeout_ms=8000,
                    combo_timeout_ms=35000,
                    dry_run=args.dry_run,
                )
            else:
                print(f"[WARN] Only {len(chat_selected)} healthy fast models for best-chat; skipping update.", file=sys.stderr)

            sync_overrides(scored, cache, cli_headers, dry_run=args.dry_run)
            if not args.dry_run:
                save_cache(cache)

            return 0


        if __name__ == "__main__":
            sys.exit(main())
      '';
    in
    {
      sops.secrets."omniroute_api_key" = { };

      sops.templates."omniroute-combo-sync.env" = {
        content = ''
          OMNIROUTE_API_KEY=${config.sops.placeholder."omniroute_api_key"}
        '';
      };

      systemd.services.omniroute-best-intelligence-sync = {
        description = "Sync OmniRoute best-intelligence & best-chat combos with live probing";
        after = [ "network-online.target" "omniroute.service" ];
        wants = [ "network-online.target" "omniroute.service" ];
        environment = {
          HOME = dataDir;
          DATA_DIR = "${dataDir}/data";
          OMNIROUTE_BASE_URL = "http://127.0.0.1:${toString port}";
          PYTHONUNBUFFERED = "1";
        };
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${syncScript}";
          EnvironmentFile = config.sops.templates."omniroute-combo-sync.env".path;
          User = "omniroute";
          Group = "omniroute";
          NoNewPrivileges = true;
          PrivateTmp = true;
          ProtectSystem = "full";
          ProtectHome = true;
        };
      };

      systemd.timers.omniroute-best-intelligence-sync = {
        description = "Periodically refresh OmniRoute combos and probe candidate health";
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = "2m";
          OnUnitActiveSec = "30m";
          RandomizedDelaySec = "3m";
          Persistent = true;
        };
      };
    };
}
