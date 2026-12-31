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
      failCooldownSeconds = 3600;

      gateScriptPath = pkgs.writeText "epic-free-games-gate.sh" ''
        #!/usr/bin/env bash
        set -euo pipefail
        export PATH="${
          lib.makeBinPath [
            pkgs.coreutils
            pkgs.curl
            pkgs.jq
            pkgs.netcat-openbsd
            pkgs.sqlite
          ]
        }:$PATH"

        HERMES_HOME="''${HERMES_HOME:-${hermesHome}}"
        STATE_DIR="$HERMES_HOME/epic-free-games"
        CLIENT_HOST=${lib.escapeShellArg cfg.clientControlHost}
        CLIENT_PORT=${toString cfg.clientControlPort}
        FEED_URL="https://store-site-backend-static.ak.epicgames.com/freeGamesPromotions?locale=en-US&country=US&allowCountries=US"
        COOLDOWN_S=${toString failCooldownSeconds}

        emit_err() {
          jq -nc --arg err "$1" --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
            '{wakeAgent:false,reason:"gate_error",error:$err,checked_at:$ts}'
          exit 0
        }

        feed="$(curl -fsS --max-time 20 -H 'Accept: application/json' "$FEED_URL" 2>/dev/null)" \
          || emit_err "failed to fetch Epic freeGamesPromotions feed"

        now_epoch="$(date -u +%s)"
        now_iso="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

        parsed="$(jq -c --argjson now "$now_epoch" '
          def ts: sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601;
          def clean: (. // "") | tostring | if . == "[]" or . == "null" or . == "None" then "" else . end;
          [ .data.Catalog.searchStore.elements[]? as $el
            | ($el.promotions // {})
            | ((.promotionalOffers // []) + (.upcomingPromotionalOffers // []))[]?
            | .promotionalOffers[]?
            | select((.discountSetting.discountType // "PERCENTAGE") == "PERCENTAGE")
            | select((.discountSetting.discountPercentage // -1) == 0)
            | (.startDate | ts) as $s | (.endDate | ts) as $e
            | select($e > $s)
            | ($el.productSlug | clean) as $ps
            | ($el.urlSlug | clean) as $us
            | (if $ps != "" then $ps else $us end) as $slug
            | (($e - $s) / 3600) as $hrs
            | {
                id: ($el.id // ""),
                title: (($el.title // "Unknown Epic free game") | tostring),
                store_url: (if $slug != "" then "https://store.epicgames.com/en-US/p/" + $slug else "https://store.epicgames.com/en-US/free-games" end),
                start: (.startDate | sub("\\.[0-9]+Z$"; "Z")),
                end: (.endDate | sub("\\.[0-9]+Z$"; "Z")),
                duration_hours: (($hrs * 100 | round) / 100),
                holiday: ($hrs <= 48 or (($el.title // "") + " " + $us | test("holiday|mystery|winter|festive|12\\s*days"; "i"))),
                _s: $s, _e: $e
              }
          ] | unique_by([.id, .start, .end]) as $all
          | ($all | map(select(._s <= $now and $now < ._e)) | sort_by(._s, .title)) as $active
          | ($all | map(select(._s > $now)) | sort_by(._s, .title) | .[0:8]) as $upcoming
          | {
              window_id: (if ($active | length) > 0 then ($active | max_by(._s) | .start) else "" end),
              window_end: (if ($active | length) > 0 then ($active | max_by(._e) | .end) else "" end),
              holiday: (($active + $upcoming) | any(.holiday)),
              offers: ($active | map(del(._s, ._e))),
              upcoming_offers: ($upcoming | map(del(._s, ._e)))
            }
        ' <<< "$feed" 2>/dev/null)" || emit_err "failed to parse Epic feed JSON"

        window_id="$(jq -r '.window_id' <<< "$parsed")"
        if [ -z "$window_id" ]; then
          jq -nc --arg ts "$now_iso" '{wakeAgent:false,reason:"no_active_free_offers",checked_at:$ts}'
          exit 0
        fi

        # 1. Already claimed? Exit before touching hyrulecastle.
        if [ -f "$STATE_DIR/last_claimed" ] && [ "$(tr -d '[:space:]' < "$STATE_DIR/last_claimed")" = "$window_id" ]; then
          jq -nc --arg w "$window_id" --arg ts "$now_iso" \
            '{wakeAgent:false,reason:"already_claimed",window_id:$w,checked_at:$ts}'
          exit 0
        fi

        # 2. Detect explicit manual run (unscheduled execution with no auto-trigger marker).
        manual_run=false
        if [ "''${HERMES_EPIC_ALLOW_FAILED_RETRY:-}" = "1" ]; then
          manual_run=true
        elif [ ! -f "$STATE_DIR/auto-trigger.active" ] && [ -r "$HERMES_HOME/cron/executions.db" ] && [ -r "$HERMES_HOME/cron/jobs.json" ]; then
          job_ids="$(jq -r '(.jobs // .) | map(select(((.script // "") | endswith("epic-free-games-gate.sh")) or ((.name // "") | ascii_downcase == "epic free games"))) | .[].id // empty' "$HERMES_HOME/cron/jobs.json" 2>/dev/null || true)"
          for jid in $job_ids; do
            [[ "$jid" =~ ^[A-Za-z0-9_-]+$ ]] || continue
            hit="$(sqlite3 -readonly "$HERMES_HOME/cron/executions.db" \
              "SELECT 1 FROM executions WHERE job_id = '$jid' AND status IN ('claimed','running') AND (scheduled_instant IS NULL OR length(scheduled_instant) = 0) LIMIT 1;" 2>/dev/null || true)"
            if [ "$hit" = "1" ]; then
              manual_run=true
              break
            fi
          done
        fi

        # 3. Respect failure cooldown on automatic runs only; manual runs always retry.
        if [ "$manual_run" = "false" ] && [ -f "$STATE_DIR/last_failed" ]; then
          read -r fail_win fail_ts _ < "$STATE_DIR/last_failed" || true
          if [ "''${fail_win:-}" = "$window_id" ] && [[ "''${fail_ts:-}" =~ ^[0-9]+$ ]] && (( now_epoch - fail_ts < COOLDOWN_S )); then
            jq -nc --arg w "$window_id" --arg ts "$now_iso" --argjson rem "$(( COOLDOWN_S - (now_epoch - fail_ts) ))" \
              '{wakeAgent:false,reason:"failed_cooldown",window_id:$w,retry_in_seconds:$rem,checked_at:$ts}'
            exit 0
          fi
        fi

        # 4. Probe hyrulecastle's Home Manager user socket (only listens while logged into GNOME).
        status_json="$(printf 'status\n' | nc -w 5 -N "$CLIENT_HOST" "$CLIENT_PORT" 2>/dev/null || true)"
        if ! jq -e '.ok == true' <<< "$status_json" >/dev/null 2>&1; then
          jq -nc --arg w "$window_id" --arg ts "$now_iso" \
            '{wakeAgent:false,reason:"host_offline",window_id:$w,checked_at:$ts}'
          exit 0
        fi

        jq -nc \
          --argjson parsed "$parsed" \
          --argjson control "$status_json" \
          --argjson manual "$manual_run" \
          --arg ts "$now_iso" \
          '{
            wakeAgent: true,
            event: "claim_epic_free_games",
            generated_at: $ts,
            manual_run: $manual,
            window_id: $parsed.window_id,
            window_end: $parsed.window_end,
            holiday: $parsed.holiday,
            offers: $parsed.offers,
            upcoming_offers: $parsed.upcoming_offers,
            control: $control
          }'
      '';

      hermesEpicBrave = pkgs.writeShellApplication {
        name = "hermes-epic-brave";
        runtimeInputs = [
          pkgs.bash
          pkgs.coreutils
          pkgs.jq
          pkgs.netcat-openbsd
        ];
        text = ''
          set -euo pipefail
          host=${lib.escapeShellArg cfg.clientControlHost}
          port=${toString cfg.clientControlPort}
          hermes_home="''${HERMES_HOME:-${hermesHome}}"
          state_dir="$hermes_home/epic-free-games"
          cmd="''${1:-}"

          send_ctl() {
            local verb="$1" timeout="$2" resp
            resp="$(printf '%s\n' "$verb" | nc -w "$timeout" -N "$host" "$port")"
            [ -n "$resp" ] || { echo "Empty response from $host:$port" >&2; return 1; }
            printf '%s\n' "$resp"
            jq -e '.ok == true' <<< "$resp" >/dev/null
          }

          case "$cmd" in
            status)  send_ctl status 5 ;;
            ensure)  send_ctl ensure 45 ;;
            release) send_ctl release 30 ;;
            gate-test)
              exec env HERMES_HOME="$hermes_home" bash "$hermes_home/scripts/epic-free-games-gate.sh"
              ;;
            record)
              window_id="''${2:-}"
              status_val="''${3:-}"
              shift 3 || true
              summary="$*"
              if [ -z "$window_id" ] || { [ "$status_val" != "claimed" ] && [ "$status_val" != "failed" ]; }; then
                echo "Usage: hermes-epic-brave record <window_id> <claimed|failed> [summary]" >&2
                exit 2
              fi
              mkdir -p "$state_dir"
              now_epoch="$(date -u +%s)"
              now_iso="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
              if [ "$status_val" = "claimed" ]; then
                printf '%s\n' "$window_id" > "$state_dir/last_claimed.tmp"
                mv -f "$state_dir/last_claimed.tmp" "$state_dir/last_claimed"
                rm -f "$state_dir/last_failed" "$state_dir/last_retry"
              else
                printf '%s %s %s\n' "$window_id" "$now_epoch" "$summary" > "$state_dir/last_failed.tmp"
                mv -f "$state_dir/last_failed.tmp" "$state_dir/last_failed"
                rm -f "$state_dir/last_retry"
              fi
              jq -nc --arg w "$window_id" --arg s "$status_val" --arg sum "$summary" --arg ts "$now_iso" \
                '{ok:true,window_id:$w,status:$s,summary:$sum,finished_at:$ts}'
              ;;
            reset)
              mode="''${2:---failed}"
              if [ "$mode" = "--all" ]; then
                rm -f "$state_dir/last_claimed" "$state_dir/last_failed" "$state_dir/last_retry"
              else
                rm -f "$state_dir/last_failed" "$state_dir/last_retry"
              fi
              jq -nc --arg mode "$mode" '{ok:true,reset:$mode}'
              ;;
            *)
              echo "Usage: hermes-epic-brave <status|ensure|release|record|reset|gate-test>" >&2
              exit 2
              ;;
          esac
        '';
      };

      triggerHandler = pkgs.writeShellApplication {
        name = "epic-free-games-trigger-handler";
        runtimeInputs = [
          hermesCfg.package
          hermesEpicBrave
          pkgs.bash
          pkgs.coreutils
          pkgs.jq
          pkgs.util-linux
        ];
        text = ''
          set -euo pipefail
          HERMES_HOME="''${HERMES_HOME:-${hermesHome}}"
          STATE_DIR="$HERMES_HOME/epic-free-games"
          JOBS_FILE="$HERMES_HOME/cron/jobs.json"
          mkdir -p "$STATE_DIR"

          # Acknowledge immediately and close the TCP socket before running Hermes.
          read -r -t 2 _ || true
          printf '{"ok":true}\n'
          exec 0<&- 1>&-

          exec 9>"$STATE_DIR/trigger.lock"
          flock -n 9 || exit 0

          now="$(date -u +%s)"
          last="$(cat "$STATE_DIR/last_trigger" 2>/dev/null || echo 0)"
          if [[ "$last" =~ ^[0-9]+$ ]] && (( now - last < 30 )); then
            exit 0
          fi
          printf '%s\n' "$now" > "$STATE_DIR/last_trigger"

          [ -r "$JOBS_FILE" ] || exit 0
          mapfile -t job_ids < <(
            jq -r '(.jobs // .)
              | map(select((.enabled // true) != false and ((.state // "scheduled") | IN("paused","completed") | not)))
              | map(select(((.script // "") | endswith("epic-free-games-gate.sh")) or ((.name // "") | ascii_downcase == "epic free games")))
              | .[].id // empty' "$JOBS_FILE" 2>/dev/null || true
          )
          [ "''${#job_ids[@]}" -gt 0 ] || exit 0

          touch "$STATE_DIR/auto-trigger.active"
          trap 'rm -f "$STATE_DIR/auto-trigger.active"' EXIT

          for jid in "''${job_ids[@]}"; do
            echo "Triggering Hermes cron job $jid" >&2
            hermes cron run "$jid" >&2 || true
          done
        '';
      };

      retryHandler = pkgs.writeShellApplication {
        name = "epic-free-games-retry-handler";
        runtimeInputs = [
          hermesCfg.package
          hermesEpicBrave
          pkgs.bash
          pkgs.coreutils
          pkgs.jq
          pkgs.netcat-openbsd
          pkgs.util-linux
        ];
        text = ''
          set -euo pipefail
          HERMES_HOME="''${HERMES_HOME:-${hermesHome}}"
          STATE_DIR="$HERMES_HOME/epic-free-games"
          JOBS_FILE="$HERMES_HOME/cron/jobs.json"
          COOLDOWN_S=${toString failCooldownSeconds}
          CLIENT_HOST=${lib.escapeShellArg cfg.clientControlHost}
          CLIENT_PORT=${toString cfg.clientControlPort}

          [ -f "$STATE_DIR/last_failed" ] || exit 0
          read -r fail_win fail_ts _ < "$STATE_DIR/last_failed" || exit 0
          [[ "''${fail_ts:-}" =~ ^[0-9]+$ ]] || exit 0

          if [ -f "$STATE_DIR/last_claimed" ] && [ "$(tr -d '[:space:]' < "$STATE_DIR/last_claimed")" = "''${fail_win:-}" ]; then
            rm -f "$STATE_DIR/last_failed" "$STATE_DIR/last_retry"
            exit 0
          fi

          now="$(date -u +%s)"
          if (( now - fail_ts < COOLDOWN_S )); then
            exit 0
          fi

          last_retry="$(cat "$STATE_DIR/last_retry" 2>/dev/null || echo 0)"
          if [[ "$last_retry" =~ ^[0-9]+$ ]] && (( now - last_retry < COOLDOWN_S )); then
            exit 0
          fi

          status_json="$(printf 'status\n' | nc -w 5 -N "$CLIENT_HOST" "$CLIENT_PORT" 2>/dev/null || true)"
          if ! jq -e '.ok == true' <<< "$status_json" >/dev/null 2>&1; then
            exit 0
          fi

          exec 9>"$STATE_DIR/trigger.lock"
          flock -n 9 || exit 0

          [ -r "$JOBS_FILE" ] || exit 0
          mapfile -t job_ids < <(
            jq -r '(.jobs // .)
              | map(select((.enabled // true) != false and ((.state // "scheduled") | IN("paused","completed") | not)))
              | map(select(((.script // "") | endswith("epic-free-games-gate.sh")) or ((.name // "") | ascii_downcase == "epic free games")))
              | .[].id // empty' "$JOBS_FILE" 2>/dev/null || true
          )
          [ "''${#job_ids[@]}" -gt 0 ] || exit 0

          printf '%s\n' "$now" > "$STATE_DIR/last_retry"
          touch "$STATE_DIR/auto-trigger.active"
          trap 'rm -f "$STATE_DIR/auto-trigger.active"' EXIT

          for jid in "''${job_ids[@]}"; do
            echo "Retrying Hermes cron job $jid after failure cooldown" >&2
            hermes cron run "$jid" >&2 || true
          done
        '';
      };

      epicSkill = ''
        ---
        name: epic-free-games
        description: Claim Epic Games Store free games on the user's single personal Brave browser on hyrulecastle, launching/releasing Brave on demand and handling weekly + daily holiday windows.
        ---

        # Epic Free Games (Personal Account)

        Use this procedure when woken by `epic-free-games-gate.sh` (or asked to claim Epic free games for the user's main account).

        ## Hard Rules

        - **Single personal account only.** Never create extra profiles or touch alt accounts.
        - **Personal Brave only.** Always use the `personal_browser` MCP server (`browser_new_tab`, `browser_goto`, `browser_page_info`, `browser_click`, `browser_close_tab`, etc.). Never use `browser_exec` (which runs Hermes's separate integrated Chromium) for Epic Free Games.
        - **Always release Brave on exit** (`hermes-epic-brave release`), whether claiming succeeded or failed. It closes Brave *only* if this run launched it, and leaves Brave open if the user already had it running.
        - **Never disturb existing user tabs.** Open your own tab(s) with `browser_new_tab` and close only the tab(s) you opened with `browser_close_tab` before finishing.
        - **Always report the outcome in your final response** (both on success and on failure)—never reply with `[SILENT]`, and do not manually call `hermes send --to telegram` (the cron job's delivery sends your final response automatically).

        ## Step-by-Step Procedure

        1. **Inspect gate output** injected into your prompt (`window_id`, `offers`, `upcoming_offers`, `holiday`).
        2. **Ensure Brave is running with CDP ready:**
           ```bash
           hermes-epic-brave ensure
           ```
           If this fails, record failure and stop.
        3. **Claim each free game in `offers` using the `personal_browser` MCP server:**
           - Open a new tab (`browser_new_tab` to each offer's `store_url` or `https://store.epicgames.com/en-US/free-games`).
           - Wait for the offer page to finish rendering before inspecting buttons (`In Library` vs `Get`).
           - **Important — Epic silent SSO bounce:** Clicking `Get` routinely bounces through `https://www.epicgames.com/id/login?...&purchaseIntentId=...` for 2–5 seconds (often with an empty body while redirecting) to refresh the store auth token before redirecting straight back to checkout. **Do NOT declare a login wall just because `location.href` briefly contains `/id/login` or `body` is empty.** Wait up to ~15 seconds (polling every 2–3 seconds) for redirects and the checkout modal/iframe to settle.
           - Only treat it as a login wall if the page **remains** on `/id/login` after loading and renders an actual sign-in form (email/password inputs or Sign In buttons).
           - For each offer in `offers`, verify whether it is already `In Library` or complete the `$0.00` Place Order checkout and confirm it is owned.
        4. **Clean up browser tabs & Brave:**
           - Close only the tab(s) you opened (`browser_close_tab`).
           - Run `hermes-epic-brave release`.
        5. **Record final window state & report:**
           - On success (all free offers claimed or already in library):
             ```bash
             hermes-epic-brave record "<window_id>" claimed "<short list of claimed/already-owned titles>"
             ```
             Then finish with a concise 1–2 line summary of what was claimed / already in library.
           - On failure:
             ```bash
             hermes-epic-brave record "<window_id>" failed "<concise reason>"
             ```
             Then finish with a concise 1–2 line failure summary naming the error and any user action needed (manually re-running the cron job retries immediately; automatic retries wait 1 hour).
        6. **Schedule note:**
           - The recurring `"Epic Free Games"` cron job (`5 11,12,15,18 * * *` in `America/New_York`) plus `hyrulecastle`'s login/resume trigger automatically handles weekly Thursday drops, daily 11:00 ET Holiday/Mystery Game drops, DST changes, and launch-minute Epic 503 retries.
           - Only if `upcoming_offers` shows an unusual drop time outside 11:00 ET, use `cronjob_manage` to schedule a one-shot run ~5 minutes after that drop time (using `scripts/epic-free-games-gate.sh`).
      '';
    in
    {
      options.services.epic-free-games = {
        enable = lib.mkEnableOption "Epic Free Games server trigger socket, bash gate script, and Hermes skill/CLI";

        clientControlHost = lib.mkOption {
          type = lib.types.str;
          example = "100.95.244.52";
          description = "Tailscale IPv4 address of the client host running the Home Manager Brave control socket.";
        };

        clientControlPort = lib.mkOption {
          type = lib.types.port;
          default = 19223;
          description = "TCP port of the client host's Brave control socket.";
        };

        triggerBindAddress = lib.mkOption {
          type = lib.types.str;
          example = "100.97.153.5";
          description = "Tailscale IPv4 address on this server to listen for client online/login trigger pings.";
        };

        triggerPort = lib.mkOption {
          type = lib.types.port;
          default = 19224;
          description = "TCP port for the client online/login systemd trigger socket.";
        };

        allowedTailscaleClients = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          example = [ "100.95.244.52" ];
          description = "Tailscale IPv4 addresses allowed to call the trigger socket.";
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

          # Install gate script as a regular file inside ~/.hermes/scripts/ (not a symlink
          # into /nix/store) so Hermes cron's scripts-dir containment check accepts it.
          systemd.services.hermes-agent.preStart = lib.mkBefore ''
            install -d -m 0750 \
              ${lib.escapeShellArg "${hermesHome}/scripts"} \
              ${lib.escapeShellArg "${hermesHome}/epic-free-games"}
            install -m 0750 \
              ${gateScriptPath} ${lib.escapeShellArg "${hermesHome}/scripts/epic-free-games-gate.sh"}
            rm -f ${lib.escapeShellArg "${hermesHome}/scripts/epic-free-games-gate.py"}
          '';

          systemd.sockets.epic-free-games-trigger = {
            description = "Epic Free Games online-signal receiver socket for Hermes Agent";
            wantedBy = [ "sockets.target" ];
            listenStreams = [ "${cfg.triggerBindAddress}:${toString cfg.triggerPort}" ];
            socketConfig = {
              Accept = true;
              FreeBind = true;
            };
          };

          systemd.services."epic-free-games-trigger@" = {
            description = "Epic Free Games online-signal handler for Hermes Agent";
            after = [
              "local-fs.target"
              "network.target"
              "hermes-agent.service"
            ];
            environment =
              {
                HOME = hermesCfg.stateDir;
                HERMES_HOME = hermesHome;
              }
              // config.services.hermes-agent.environment;
            serviceConfig = {
              Type = "simple";
              User = hermesCfg.user;
              Group = hermesCfg.group;
              EnvironmentFile = hermesCfg.environmentFiles;
              ExecStart = lib.getExe triggerHandler;
              StandardInput = "socket";
              StandardOutput = "socket";
              StandardError = "journal";
              UMask = "0007";
              NoNewPrivileges = true;
              PrivateTmp = true;
              ProtectSystem = "strict";
              ReadWritePaths = [ hermesCfg.stateDir ];
            };
          };

          systemd.timers.epic-free-games-retry = {
            description = "Retry Epic Free Games claim 1 hour after a failure";
            wantedBy = [ "timers.target" ];
            timerConfig = {
              OnCalendar = "*:0/2";
              AccuracySec = "30s";
              Unit = "epic-free-games-retry.service";
            };
          };

          systemd.services.epic-free-games-retry = {
            description = "Retry Epic Free Games claim after failure cooldown";
            after = [
              "local-fs.target"
              "network.target"
              "hermes-agent.service"
            ];
            unitConfig = {
              ConditionPathExists = "${hermesHome}/epic-free-games/last_failed";
            };
            environment =
              {
                HOME = hermesCfg.stateDir;
                HERMES_HOME = hermesHome;
              }
              // config.services.hermes-agent.environment;
            serviceConfig = {
              Type = "oneshot";
              User = hermesCfg.user;
              Group = hermesCfg.group;
              EnvironmentFile = hermesCfg.environmentFiles;
              ExecStart = lib.getExe retryHandler;
              StandardError = "journal";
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
