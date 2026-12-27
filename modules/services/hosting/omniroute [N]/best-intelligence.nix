{
  flake.modules.nixos.omniroute =
    { pkgs, lib, config, ... }:
    let
      port = 20128;
      dataDir = "/var/lib/omniroute";

      # Declarative policy for the dynamic "best-intelligence" combo.
      # Zero hardcoded model IDs: models are discovered live from OmniRoute
      # and ranked against the official LMArena Hugging Face leaderboard
      # (the same upstream dataset OmniRoute's own arenaEloHfSource uses).
      comboName = "best-intelligence";
      maxEloGap = 95; # Keep only models within 95 ELO of #1 on LMArena coding
      minElo = 1400; # Absolute floor safety net
      minModels = 3; # Abort without mutating if fewer than 3 models qualify
      maxModels = 25; # Top-N models to keep in the combo
      maxPerProvider = 4; # Cap per provider so no single provider crowds out fallbacks

      # Free-tier providers allowed beyond OmniRoute's strict :free catalog.
      # OpenRouter is ALWAYS restricted to `:free`-suffixed models in the script.
      # Any paid provider (openai, anthropic, codex, etc.) is excluded by default.
      freeProviders = [
        "cerebras"
        "cloudflare-playground"
        "cohere"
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
        flakeIgnore = [ "E501" ];
      } ''
        import argparse
        import json
        import os
        import re
        import subprocess
        import sys
        import tempfile
        import time
        import urllib.parse
        import urllib.request

        BASE_URL = os.environ.get("OMNIROUTE_BASE_URL", "http://127.0.0.1:${toString port}")
        OMNI_BIN = os.environ.get("OMNIROUTE_BIN", "${lib.getExe pkgs.unstable.omniroute}")
        COMBO_NAME = os.environ.get("COMBO_NAME", "${comboName}")
        MAX_ELO_GAP = float(os.environ.get("MAX_ELO_GAP", "${toString maxEloGap}"))
        MIN_ELO = float(os.environ.get("MIN_ELO", "${toString minElo}"))
        MIN_MODELS = int(os.environ.get("MIN_MODELS", "${toString minModels}"))
        MAX_MODELS = int(os.environ.get("MAX_MODELS", "${toString maxModels}"))
        MAX_PER_PROVIDER = int(os.environ.get("MAX_PER_PROVIDER", "${toString maxPerProvider}"))
        FREE_PROVIDERS = set(json.loads(os.environ.get("FREE_PROVIDERS_JSON", '${builtins.toJSON freeProviders}')))

        HF_FILTER_URL = "https://datasets-server.huggingface.co/filter"
        HF_DATASET = "lmarena-ai/leaderboard-dataset"
        EFFORT_WORDS = {"high", "low", "medium", "xhigh", "max", "thinking"}
        NON_CHAT_SUBSTRINGS = (
            "whisper", "transcribe", "embed", "lyria", "veo", "seedance",
            "image", "video", "voice", "sam-", "guard", "gliner", "tts",
            "ocr", "rerank", "moderation", "audio", "robotics", "nano-banana",
        )


        def http_get_json(url, headers=None, timeout=20, attempts=3):
            last_err = None
            req_headers = {"User-Agent": "omniroute-best-intelligence-sync/1.0"}
            if headers:
                req_headers.update(headers)
            for attempt in range(1, attempts + 1):
                try:
                    req = urllib.request.Request(url, headers=req_headers)
                    with urllib.request.urlopen(req, timeout=timeout) as resp:
                        return json.loads(resp.read().decode("utf-8", "replace"))
                except Exception as exc:
                    last_err = exc
                    if attempt < attempts:
                        time.sleep(1.5 * attempt)
            raise RuntimeError(f"GET {url} failed after {attempts} attempts: {last_err}")


        def omni_cli(*args):
            cmd = [OMNI_BIN, "--base-url", BASE_URL, "--output", "json", *args]
            proc = subprocess.run(cmd, capture_output=True, text=True, timeout=30)
            if proc.returncode != 0:
                raise RuntimeError(
                    f"omniroute CLI failed ({proc.returncode}): {proc.stderr.strip() or proc.stdout.strip()}"
                )
            # Strip ANSI escapes and leading informational stdout lines before JSON payload
            out = re.sub(r"\x1b\[[0-9;]*[A-Za-z]", "", proc.stdout)
            for m in re.finditer(r"(?m)^[\t ]*[\{\[]", out):
                return json.loads(out[m.start():])
            return {}


        def slugify_arena_name(display_name):
            name = display_name.strip()
            effort = ""
            m = re.search(r"\s*\(([^)]*)\)\s*$", name)
            if m:
                inner = m.group(1).strip().lower()
                if inner in EFFORT_WORDS:
                    effort = inner
                name = name[:m.start()]
            base = re.sub(r"\s+", "-", name.strip().lower())
            full = f"{base}-{effort}" if effort else base
            return base, full


        def fetch_lmarena(category):
            scores = {}
            top_elo = 0.0
            publish_date = None
            for offset in range(0, 600, 100):
                url = HF_FILTER_URL + "?" + urllib.parse.urlencode({
                    "dataset": HF_DATASET,
                    "config": "text",
                    "split": "latest",
                    "where": f"\"category\"='{category}'",
                    "offset": offset,
                    "length": 100,
                })
                data = http_get_json(url, timeout=25)
                rows = data.get("rows") or []
                if not rows:
                    break
                for item in rows:
                    row = item.get("row") or {}
                    mname = row.get("model_name")
                    rating = row.get("rating")
                    if not mname or rating is None:
                        continue
                    rating = float(rating)
                    if rating > top_elo:
                        top_elo = rating
                    if not publish_date and row.get("leaderboard_publish_date"):
                        publish_date = str(row["leaderboard_publish_date"])
                    base, full = slugify_arena_name(mname)
                    for key in (full, base):
                        if key and (key not in scores or rating > scores[key][0]):
                            scores[key] = (rating, mname)
                if len(rows) < 100:
                    break
            return scores, top_elo, publish_date


        def lookup_elo(model_str, table):
            bare = model_str.split("/")[-1]
            bare = re.sub(r":free$", "", bare, flags=re.IGNORECASE).lower().strip()
            if bare in table:
                return table[bare]
            v1 = re.sub(r"-(it|instruct|fp8|bf16|fast|exl3|preview|latest|free)$", "", bare)
            v2 = re.sub(r"-(20\d{2}|0\d{3}|1\d{3}|2\d{3})(-[a-z0-9]+)?$", "", v1)
            for cand in (v1, v2, v1.replace(":", "-"), v2.replace(":", "-")):
                if cand in table:
                    return table[cand]
            best = None
            best_len = 0
            for key, val in table.items():
                if len(key) >= 6 and any((
                    bare.startswith(key + "-"),
                    bare.startswith(key + "."),
                    key.startswith(bare + "-"),
                )):
                    if len(key) > best_len:
                        best = val
                        best_len = len(key)
            return best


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
            return True


        def build_ranked_models(api_key):
            auth = {"Authorization": f"Bearer {api_key}"} if api_key else {}

            # 1. Discover live reachable models from OmniRoute official /api/v1 endpoints
            free_cands = http_get_json(f"{BASE_URL}/api/v1/auto-combo/coding:free/candidates", headers=auth)
            all_cands = http_get_json(f"{BASE_URL}/api/v1/auto-combo/coding/candidates", headers=auth)
            models_resp = http_get_json(f"{BASE_URL}/api/v1/models", headers=auth)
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

            # 2. Fetch official LMArena coding (primary) + overall (fallback) leaderboards
            coding_elo, top_coding_elo, publish_date = fetch_lmarena("coding")
            overall_elo, _, _ = fetch_lmarena("overall")
            if not coding_elo or top_coding_elo <= 0:
                raise RuntimeError("LMArena coding leaderboard returned empty results")

            cutoff = max(MIN_ELO, top_coding_elo - MAX_ELO_GAP)

            # 3. Match, filter by chat capability & ELO floor, and rank
            scored = []
            for ms, prov in eligible.items():
                meta = meta_by_id.get(ms, {})
                if not is_chat_capable(ms, meta):
                    continue
                hit = lookup_elo(ms, coding_elo) or lookup_elo(ms, overall_elo)
                if not hit:
                    continue
                elo, arena_name = hit
                if elo < cutoff:
                    continue
                scored.append((elo, ms, prov, arena_name))

            scored.sort(key=lambda item: (-item[0], item[1]))

            # 4. Enforce per-provider diversity cap and total cap
            selected = []
            per_prov = {}
            for elo, ms, prov, arena_name in scored:
                count = per_prov.get(prov, 0)
                if count >= MAX_PER_PROVIDER:
                    continue
                per_prov[prov] = count + 1
                selected.append((elo, ms, prov, arena_name))
                if len(selected) >= MAX_MODELS:
                    break

            return selected, cutoff, top_coding_elo, publish_date


        def main():
            parser = argparse.ArgumentParser(description="Sync OmniRoute best-intelligence combo from LMArena ELO")
            parser.add_argument("--dry-run", action="store_true", help="Print ranked models without updating OmniRoute")
            args = parser.parse_args()

            api_key = os.environ.get("OMNIROUTE_API_KEY", "").strip()
            selected, cutoff, top_elo, pub_date = build_ranked_models(api_key)

            if len(selected) < MIN_MODELS:
                print(
                    f"[WARN] Only {len(selected)} models cleared ELO >= {cutoff:.1f} "
                    f"(min required: {MIN_MODELS}); leaving '{COMBO_NAME}' untouched.",
                    file=sys.stderr,
                )
                return 0

            model_ids = [ms for _, ms, _, _ in selected]
            desc = (
                f"Auto-synced from LMArena coding ELO >= {cutoff:.0f} "
                f"(top {top_elo:.0f} - {MAX_ELO_GAP:.0f}, snapshot {pub_date or 'latest'}, "
                f"{len(model_ids)} free models)."
            )

            print(f"LMArena top={top_elo:.1f} cutoff={cutoff:.1f} snapshot={pub_date} selected={len(model_ids)}")
            for idx, (elo, ms, _, arena_name) in enumerate(selected, 1):
                print(f"  {idx:2d}. {elo:6.1f}  {ms}  ({arena_name})")

            if args.dry_run:
                print(f"[DRY-RUN] Would set '{COMBO_NAME}' description: {desc}")
                return 0

            # Read current combos via official omniroute CLI (uses built-in local CLI auth)
            combos_resp = omni_cli("api", "combos", "get-api-combos")
            combos = combos_resp.get("combos") if isinstance(combos_resp, dict) else combos_resp
            if not isinstance(combos, list):
                raise RuntimeError(f"Unexpected combos response shape: {type(combos_resp).__name__}")

            existing = next((c for c in combos if c.get("name") == COMBO_NAME), None)

            if existing:
                current_ids = [
                    (m if isinstance(m, str) else m.get("model"))
                    for m in (existing.get("models") or [])
                ]
                if current_ids == model_ids:
                    print(f"[NOOP] '{COMBO_NAME}' already matches all {len(model_ids)} models.")
                    return 0
                payload = {"models": model_ids, "description": desc}
                with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as tf:
                    json.dump(payload, tf)
                    body_path = tf.name
                try:
                    omni_cli(
                        "api", "combos", "patch-api-combos-id-",
                        "--id", str(existing["id"]),
                        "--body", f"@{body_path}",
                    )
                finally:
                    os.unlink(body_path)
                print(f"[UPDATED] '{COMBO_NAME}' ({existing['id']}) -> {len(model_ids)} models.")
            else:
                payload = {
                    "name": COMBO_NAME,
                    "strategy": "auto",
                    "models": model_ids,
                    "description": desc,
                    "config": {"auto": {"explorationRate": 0}},
                }
                with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as tf:
                    json.dump(payload, tf)
                    body_path = tf.name
                try:
                    omni_cli("api", "combos", "post-api-combos", "--body", f"@{body_path}")
                finally:
                    os.unlink(body_path)
                print(f"[CREATED] '{COMBO_NAME}' -> {len(model_ids)} models.")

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
        description = "Sync OmniRoute best-intelligence combo from live LMArena ELO rankings";
        after = [ "network-online.target" "omniroute.service" ];
        wants = [ "network-online.target" "omniroute.service" ];
        environment = {
          HOME = dataDir;
          DATA_DIR = "${dataDir}/data";
          OMNIROUTE_BASE_URL = "http://127.0.0.1:${toString port}";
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
        description = "Periodically refresh OmniRoute best-intelligence combo";
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = "2m";
          OnUnitActiveSec = "6h";
          RandomizedDelaySec = "10m";
          Persistent = true;
        };
      };
    };
}
