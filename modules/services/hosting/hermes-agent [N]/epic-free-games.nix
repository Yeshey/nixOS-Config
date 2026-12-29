{ ... }:
{
  flake.modules.nixos.epic-free-games =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.services.epic-free-games;
      hermesCfg = config.services.hermes-agent;
      hermesHome = "${hermesCfg.stateDir}/.hermes";
      tailscaleIface = config.services.tailscale.interfaceName;
      controlUrl = lib.removeSuffix "/" cfg.clientControlUrl;

      gateScriptText = builtins.replaceStrings
        [ "@HERMES_HOME@" "@CONTROL_URL@" ]
        [ hermesHome controlUrl ]
        (builtins.readFile ./_epic/gate.py);

      gateScriptFile = pkgs.writeText "epic-free-games-gate.py" gateScriptText;

      hermesEpicBrave = pkgs.writeShellApplication {
        name = "hermes-epic-brave";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.curl
          pkgs.python3
        ];
        text = ''
          set -euo pipefail
          control_url=${lib.escapeShellArg controlUrl}
          hermes_home="''${HERMES_HOME:-${hermesHome}}"
          cmd="''${1:-}"
          case "$cmd" in
            status)
              exec curl -fsS --max-time 10 "$control_url/status"
              ;;
            ensure)
              exec curl -fsS --max-time 45 -X POST "$control_url/brave/ensure"
              ;;
            release)
              exec curl -fsS --max-time 30 -X POST "$control_url/brave/release"
              ;;
            gate-test)
              exec env HERMES_HOME="$hermes_home" HERMES_EPIC_GATE_DRY_RUN=1 \
                python3 "$hermes_home/scripts/epic-free-games-gate.py"
              ;;
            reset)
              target="''${2:---failed}"
              exec python3 - "$hermes_home" "$target" <<'PY'
          import fcntl, json, os, sys, tempfile
          from datetime import datetime, timezone
          from pathlib import Path

          hermes_home = Path(sys.argv[1])
          target = sys.argv[2]
          state_dir = hermes_home / "epic-free-games"
          state_file = state_dir / "state.json"
          lock_file = state_dir / "state.lock"
          now = datetime.now(timezone.utc).replace(microsecond=0).strftime("%Y-%m-%dT%H:%M:%SZ")

          state_dir.mkdir(parents=True, exist_ok=True)
          removed = []
          with lock_file.open("a+", encoding="utf-8") as lfh:
              fcntl.flock(lfh.fileno(), fcntl.LOCK_EX)
              try:
                  if state_file.exists():
                      data = json.loads(state_file.read_text(encoding="utf-8"))
                  else:
                      data = {"version": 1, "windows": {}}
                  windows = data.setdefault("windows", {})
                  if target == "--failed":
                      keys = [k for k, v in list(windows.items()) if isinstance(v, dict) and v.get("status") == "failed"]
                  else:
                      keys = [target] if target in windows else []
                  for k in keys:
                      windows.pop(k, None)
                      removed.append(k)
                  if removed:
                      data["updated_at"] = now
                      fd, tmp = tempfile.mkstemp(prefix="state.", suffix=".tmp", dir=str(state_dir))
                      with os.fdopen(fd, "w", encoding="utf-8") as tfh:
                          json.dump(data, tfh, indent=2, sort_keys=True)
                          tfh.write("\n")
                          tfh.flush()
                          os.fsync(tfh.fileno())
                      os.replace(tmp, state_file)
              finally:
                  fcntl.flock(lfh.fileno(), fcntl.LOCK_UN)
          print(json.dumps({"ok": True, "removed": removed}))
          PY
              ;;
            record)
              window_id="''${2:-}"
              status_val="''${3:-}"
              shift 3 || true
              summary="$*"
              if [ -z "$window_id" ] || [ -z "$status_val" ]; then
                echo "Usage: hermes-epic-brave record <window_id> <claimed|failed> [summary]" >&2
                exit 2
              fi
              exec python3 - "$hermes_home" "$window_id" "$status_val" "$summary" <<'PY'
          import fcntl, json, os, sys, tempfile
          from datetime import datetime, timezone
          from pathlib import Path

          hermes_home = Path(sys.argv[1])
          window_id, status_val, summary = sys.argv[2], sys.argv[3], sys.argv[4]
          state_dir = hermes_home / "epic-free-games"
          state_file = state_dir / "state.json"
          lock_file = state_dir / "state.lock"
          now = datetime.now(timezone.utc).replace(microsecond=0).strftime("%Y-%m-%dT%H:%M:%SZ")

          state_dir.mkdir(parents=True, exist_ok=True)
          with lock_file.open("a+", encoding="utf-8") as lfh:
              fcntl.flock(lfh.fileno(), fcntl.LOCK_EX)
              try:
                  if state_file.exists():
                      data = json.loads(state_file.read_text(encoding="utf-8"))
                  else:
                      data = {"version": 1, "windows": {}}
                  windows = data.setdefault("windows", {})
                  entry = windows.get(window_id)
                  if not isinstance(entry, dict):
                      entry = {"window_id": window_id}
                  entry["status"] = status_val
                  entry["finished_at"] = now
                  if summary:
                      entry["summary"] = summary
                  windows[window_id] = entry
                  data["updated_at"] = now
                  fd, tmp = tempfile.mkstemp(prefix="state.", suffix=".tmp", dir=str(state_dir))
                  with os.fdopen(fd, "w", encoding="utf-8") as tfh:
                      json.dump(data, tfh, indent=2, sort_keys=True)
                      tfh.write("\n")
                      tfh.flush()
                      os.fsync(tfh.fileno())
                  os.replace(tmp, state_file)
              finally:
                  fcntl.flock(lfh.fileno(), fcntl.LOCK_UN)
          print(json.dumps({"ok": True, "window_id": window_id, "status": status_val, "finished_at": now}))
          PY
              ;;
            *)
              echo "Usage: hermes-epic-brave <status|ensure|release|record|reset|gate-test>" >&2
              exit 2
              ;;
          esac
        '';
      };

      epicSkill = ''
        ---
        name: epic-free-games
        description: Claim Epic Games Store free games on the user's single personal Brave browser on hyrulecastle, launching/releasing Brave on demand and handling weekly + daily holiday windows.
        ---

        # Epic Free Games (Personal Account)

        Use this procedure when woken by the `epic-free-games-gate.py` cron gate (or asked to claim Epic free games for the user's main account).

        ## Hard Rules

        - **Single personal account only.** Never create extra profiles or touch alt accounts.
        - **Personal Brave only.** Always use the `personal_browser` MCP server (`browser_new_tab`, `browser_goto`, `browser_page_info`, `browser_click`, `browser_close_tab`, etc.). Never use `browser_exec` (which runs Hermes's separate integrated Chromium) for Epic Free Games.
        - **Always release Brave on exit** (`hermes-epic-brave release`), whether claiming succeeded or failed. It automatically quits Brave *only* if this run launched it, and leaves Brave open if the user already had it running.
        - **Never disturb existing user tabs.** Open your own tab(s) with `browser_new_tab` and close only the tab(s) you opened with `browser_close_tab` before finishing.
        - **Always report the outcome in your final response** (both on success and on failure)—never reply with `[SILENT]`, and do not manually call `hermes send --to telegram` (the cron job's Telegram delivery sends your final response automatically without duplicates).

        ## Step-by-Step Procedure

        1. **Inspect gate output** injected into your prompt (`window_id`, `offers`, `upcoming_offers`, `holiday`).
        2. **Ensure Brave is running with CDP ready:**
           ```bash
           hermes-epic-brave ensure
           ```
           If this fails (e.g. GNOME session inactive or Brave launch error), record failure and alert Telegram once, then stop.
        3. **Claim each free game in `offers` using the `personal_browser` MCP server:**
           - Open a new tab (`browser_new_tab` to `https://store.epicgames.com/en-US/free-games` or each offer's `store_url`).
           - Wait for the offer page to finish rendering before inspecting buttons (`In Library` vs `Get`).
           - **Important — Epic silent SSO bounce:** Clicking `Get` routinely bounces through `https://www.epicgames.com/id/login?...&purchaseIntentId=...` for 2–5 seconds (often with an empty body while redirecting) to refresh the store auth token before redirecting straight back to checkout. **Do NOT declare a login wall just because `location.href` briefly contains `/id/login` or `body` is empty.** Wait up to ~15 seconds (polling every 2–3 seconds) for redirects and the checkout modal/iframe to settle.
           - Only treat it as a login wall if the page **remains** on `/id/login` after loading and renders an actual sign-in form (e.g. email/password inputs or Sign In provider buttons).
           - If an actual login screen, 2FA, CAPTCHA / human verification, age-gate error, or checkout failure blocks claiming: stop immediately—never ask for passwords in chat and do not loop endlessly.
           - For each offer in `offers`, verify whether it is already `In Library` or complete the `$0.00` Place Order checkout and confirm it is owned.
        4. **Clean up browser tabs & Brave:**
           - Close only the tab(s) you opened during this run (`browser_close_tab`).
           - Run:
             ```bash
             hermes-epic-brave release
             ```
        5. **Record final window state & report:**
           - On success (all free offers claimed or already in library):
             ```bash
             hermes-epic-brave record "<window_id>" claimed "<short list of claimed/already-owned titles>"
             ```
             Then finish with a concise 1–2 line summary of what was claimed / already in library (plus whether a holiday daily event is active).
           - On failure:
             ```bash
             hermes-epic-brave record "<window_id>" failed "<concise reason>"
             ```
             Then finish with a concise 1–2 line failure summary naming the error and any user action needed (note that manually re-running the cron job will automatically retry a `failed` window; do not promise that tomorrow's scheduled run will claim an offer whose window expires at tomorrow's drop).
        6. **Holiday / daily event check:**
           - Check `holiday` and `upcoming_offers` from the gate output.
           - The recurring `"Epic Free Games"` cron job at `5 16 * * *` UTC (plus `hyrulecastle`'s login/resume trigger) already handles both weekly Thursday 16:00 UTC drops and daily 16:00 UTC Holiday/Mystery Games drops automatically without double-claiming (each drop has its own `window_id`).
           - Only if `upcoming_offers` shows an unusual drop time *not* at 16:00 UTC, use `cronjob_manage` to schedule a one-shot run ~5 minutes after that drop time (using `scripts/epic-free-games-gate.py`).
      '';
    in
    {
      options.services.epic-free-games = {
        enable = lib.mkEnableOption "Epic Free Games server trigger, gate script, and Hermes skill/CLI";

        clientControlUrl = lib.mkOption {
          type = lib.types.str;
          example = "http://100.95.244.52:19223";
          description = "Tailscale URL of the client host's `epic-free-games-client` control API.";
        };

        triggerBindAddress = lib.mkOption {
          type = lib.types.str;
          example = "100.97.153.5";
          description = "Tailscale IPv4 address on this server to listen for client online/login trigger pings.";
        };

        triggerPort = lib.mkOption {
          type = lib.types.port;
          default = 19224;
          description = "TCP port for the client online/login trigger endpoint (`POST /trigger`).";
        };

        allowedTailscaleClients = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          example = [ "100.95.244.52" ];
          description = "Tailscale IPv4 addresses allowed to call the trigger endpoint.";
        };
      };

      config = lib.mkMerge [
        (lib.mkIf cfg.enable {
          assertions = [
            {
              assertion = config.services.hermes-agent.enable;
              message = "services.epic-free-games requires services.hermes-agent.enable = true.";
            }
            {
              assertion = cfg.allowedTailscaleClients != [ ];
              message = "services.epic-free-games: set allowedTailscaleClients so only the personal browser host can trigger runs.";
            }
          ];

          environment.systemPackages = [ hermesEpicBrave ];

          services.hermes-agent = {
            extraPackages = [ hermesEpicBrave ];
            hermesHomeFiles = {
              "skills/epic-free-games/SKILL.md" = epicSkill;
            };
          };

          # Install gate.py as a regular file inside ~/.hermes/scripts/ (not a symlink
          # into /nix/store) so Hermes cron's scripts-dir containment check accepts it.
          systemd.services.hermes-agent.preStart = lib.mkBefore ''
            install -d -m 0750 \
              ${lib.escapeShellArg "${hermesHome}/scripts"} \
              ${lib.escapeShellArg "${hermesHome}/epic-free-games"}
            install -m 0750 \
              ${gateScriptFile} ${lib.escapeShellArg "${hermesHome}/scripts/epic-free-games-gate.py"}
          '';

          systemd.services.epic-free-games-trigger = {
            description = "Epic Free Games online-signal receiver for Hermes Agent";
            wantedBy = [ "multi-user.target" ];
            after = [
              "local-fs.target"
              "network.target"
              "hermes-agent.service"
            ];
            wants = [ "hermes-agent.service" ];
            path = [
              hermesCfg.package
              hermesEpicBrave
              pkgs.bash
              pkgs.coreutils
              pkgs.curl
              pkgs.jq
              pkgs.python3
            ];
            environment =
              {
                HOME = hermesCfg.stateDir;
                HERMES_HOME = hermesHome;
                HERMES_BIN = "${hermesCfg.package}/bin/hermes";
                EPIC_TRIGGER_LISTEN_HOST = cfg.triggerBindAddress;
                EPIC_TRIGGER_LISTEN_PORT = toString cfg.triggerPort;
              }
              // config.services.hermes-agent.environment;
            preStart = ''
              install -d -m 0750 ${lib.escapeShellArg "${hermesHome}/scripts"} ${lib.escapeShellArg "${hermesHome}/epic-free-games"}
              install -m 0750 ${gateScriptFile} ${lib.escapeShellArg "${hermesHome}/scripts/epic-free-games-gate.py"}
            '';
            serviceConfig = {
              Type = "simple";
              User = hermesCfg.user;
              Group = hermesCfg.group;
              EnvironmentFile = hermesCfg.environmentFiles;
              ExecStart = "${pkgs.python3}/bin/python3 ${./_epic/trigger_server.py}";
              Restart = "always";
              RestartSec = 3;
              UMask = "0007";
              NoNewPrivileges = true;
              PrivateTmp = true;
              ProtectSystem = "strict";
              ReadWritePaths = [ hermesCfg.stateDir ];
            };
          };
        })

        (lib.mkIf (cfg.enable && config.networking.nftables.enable) {
          networking.nftables.tables.epic-free-games-trigger = {
            family = "inet";
            content = ''
              chain input {
                type filter hook input priority filter - 5; policy accept;
                iifname "${tailscaleIface}" ip daddr ${cfg.triggerBindAddress} tcp dport ${toString cfg.triggerPort} ip saddr { ${lib.concatStringsSep ", " cfg.allowedTailscaleClients} } accept
                ip daddr ${cfg.triggerBindAddress} tcp dport ${toString cfg.triggerPort} drop
              }
            '';
          };
        })

        (lib.mkIf (cfg.enable && config.networking.firewall.enable && !config.networking.nftables.enable) {
          networking.firewall.extraCommands = ''
            ${lib.concatMapStrings (client: ''
              iptables -w -I nixos-fw 1 -i ${tailscaleIface} -p tcp -d ${cfg.triggerBindAddress} --dport ${toString cfg.triggerPort} -s ${client} -j ACCEPT
            '') cfg.allowedTailscaleClients}
            iptables -w -I nixos-fw ${toString (builtins.length cfg.allowedTailscaleClients + 1)} -i ${tailscaleIface} -p tcp -d ${cfg.triggerBindAddress} --dport ${toString cfg.triggerPort} -j DROP
          '';
        })
      ];
    };
}
