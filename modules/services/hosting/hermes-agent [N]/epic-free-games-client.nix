{ config, ... }:
let
  hm = config.flake.modules.homeManager;

  mkSignalScript =
    {
      lib,
      pkgs,
      host,
      port,
    }:
    pkgs.writeShellApplication {
      name = "epic-free-games-online-signal";
      runtimeInputs = [
        pkgs.coreutils
        pkgs.netcat-openbsd
      ];
      text = ''
        set -euo pipefail
        host=${lib.escapeShellArg host}
        port=${toString port}
        # Retry for up to ~2 minutes while Wi-Fi / Tailscale comes up after login or resume.
        for _ in $(seq 1 12); do
          if printf 'trigger\n' | nc -w 5 -N "$host" "$port" >/dev/null 2>&1; then
            exit 0
          fi
          sleep 10
        done
        exit 0
      '';
    };
in
{
  flake.modules.homeManager.epic-free-games-client = {
    key = "flake.modules.homeManager.epic-free-games-client:base";
    imports = [
      (
        {
          config,
          lib,
          pkgs,
          ...
        }:
        let
          cfg = config.services.epic-free-games-client;

          braveCtl = pkgs.writeShellApplication {
            name = "epic-free-games-brave-ctl";
            runtimeInputs = [
              pkgs.coreutils
              pkgs.curl
              pkgs.gawk
              pkgs.gnugrep
              pkgs.gnused
              pkgs.procps
              pkgs.systemd
              pkgs.util-linux
            ];
            text = ''
              set -euo pipefail
              cdp_port=${toString cfg.cdpPort}
              brave_bin="${pkgs.brave}/bin/brave"
              brave_unit="epic-free-games-brave-run.service"
              run_dir="''${XDG_RUNTIME_DIR:-/run/user/$UID}"
              owned_file="$run_dir/epic-free-games-brave.owned"
              lock_file="$run_dir/epic-free-games-brave.lock"

              cdp_ready() {
                curl -fsS --max-time 2 "http://127.0.0.1:$cdp_port/json/version" 2>/dev/null \
                  | grep -q '"webSocketDebuggerUrl"'
              }

              proc_starttime() {
                awk '{ sub(/^.*\)[[:space:]]+/, ""); print $20 }' "/proc/$1/stat" 2>/dev/null || true
              }

              proc_scope() {
                sed -n 's|.*/\([^/]*\.scope\)$|\1|p' "/proc/$1/cgroup" 2>/dev/null | head -n 1 || true
              }

              find_brave_pid() {
                local p cmd
                for p in /proc/[0-9]*; do
                  [ -r "$p/cmdline" ] || continue
                  [ "$(stat -c '%u' "$p" 2>/dev/null)" = "$UID" ] || continue
                  cmd="$(tr '\0' '\n' < "$p/cmdline" 2>/dev/null || true)"
                  case "$cmd" in
                    *"/opt/brave.com/brave/brave"*)
                      case "$cmd" in
                        *"--type="*) continue ;;
                      esac
                      printf '%s\n' "''${p#/proc/}"
                      return 0
                      ;;
                  esac
                done
                return 1
              }

              owned_alive() {
                [ -f "$owned_file" ] || return 1
                local pid st _scope cur
                read -r pid st _scope < "$owned_file" || return 1
                if [ -n "''${pid:-}" ] && [ -n "''${st:-}" ]; then
                  cur="$(proc_starttime "$pid")"
                  [ "$cur" = "$st" ] && return 0
                fi
                systemctl --user is-active --quiet "$brave_unit" 2>/dev/null
              }

              read -r -t 5 cmd || cmd="status"
              cmd="''${cmd%%$'\r'}"
              cmd="''${cmd%% *}"

              exec 9>"$lock_file"
              flock 9

              case "$cmd" in
                status)
                  ready=false
                  if cdp_ready; then ready=true; fi
                  owned=false
                  if owned_alive; then
                    owned=true
                  else
                    rm -f "$owned_file"
                  fi
                  running="$ready"
                  if [ "$running" = "false" ] && pgrep -u "$UID" -f "/opt/brave.com/brave/brave" >/dev/null 2>&1; then
                    running=true
                  fi
                  printf '{"ok":true,"gnome_active":true,"brave_running":%s,"brave_owned":%s,"cdp_ready":%s}\n' \
                    "$running" "$owned" "$ready"
                  ;;
                ensure)
                  if cdp_ready; then
                    owned=false; owned_alive && owned=true
                    printf '{"ok":true,"launched":false,"brave_owned":%s,"cdp_ready":true}\n' "$owned"
                    exit 0
                  fi
                  if pgrep -u "$UID" -f "/opt/brave.com/brave/brave" >/dev/null 2>&1; then
                    for _ in $(seq 1 20); do
                      if cdp_ready; then
                        printf '{"ok":true,"launched":false,"brave_owned":false,"cdp_ready":true}\n'
                        exit 0
                      fi
                      sleep 0.5
                    done
                    printf '{"ok":false,"error":"brave_running_without_cdp"}\n'
                    exit 0
                  fi

                  systemctl --user reset-failed "$brave_unit" 2>/dev/null || true
                  systemd-run --user --unit="$brave_unit" \
                    --property=CollectMode=inactive-or-failed \
                    --property=KillMode=control-group \
                    -- "$brave_bin" --no-first-run --no-default-browser-check about:blank >/dev/null 2>&1

                  for _ in $(seq 1 60); do
                    if cdp_ready; then
                      pid="$(find_brave_pid || true)"
                      st=""; scope=""
                      if [ -n "$pid" ]; then
                        st="$(proc_starttime "$pid")"
                        scope="$(proc_scope "$pid")"
                      fi
                      printf '%s %s %s\n' "''${pid:-0}" "''${st:-none}" "''${scope:-none}" > "$owned_file"
                      printf '{"ok":true,"launched":true,"brave_owned":true,"cdp_ready":true}\n'
                      exit 0
                    fi
                    sleep 0.5
                  done

                  systemctl --user stop "$brave_unit" 2>/dev/null || true
                  rm -f "$owned_file"
                  printf '{"ok":false,"error":"brave_cdp_timeout"}\n'
                  ;;
                release)
                  if ! owned_alive; then
                    rm -f "$owned_file"
                    printf '{"ok":true,"closed":false,"brave_owned":false,"reason":"not_owned"}\n'
                    exit 0
                  fi
                  read -r pid st scope < "$owned_file" || true
                  if [ -n "''${pid:-}" ] && [ "''${pid:-0}" != "0" ] && [ "$(proc_starttime "$pid")" = "''${st:-}" ]; then
                    if [ -z "''${scope:-}" ] || [ "$scope" = "none" ]; then
                      scope="$(proc_scope "$pid")"
                    fi
                    kill -TERM "$pid" 2>/dev/null || true
                    for _ in $(seq 1 32); do
                      [ "$(proc_starttime "$pid")" = "$st" ] || break
                      sleep 0.25
                    done
                  fi
                  systemctl --user stop "$brave_unit" 2>/dev/null || true
                  if [ -n "''${scope:-}" ] && [[ "$scope" == *.scope ]]; then
                    systemctl --user stop "$scope" 2>/dev/null || true
                  fi
                  if [ -n "''${pid:-}" ] && [ "''${pid:-0}" != "0" ] && [ "$(proc_starttime "$pid")" = "''${st:-}" ]; then
                    kill -KILL "$pid" 2>/dev/null || true
                  fi
                  rm -f "$owned_file"
                  printf '{"ok":true,"closed":true,"brave_owned":false}\n'
                  ;;
                *)
                  printf '{"ok":false,"error":"unknown_command"}\n'
                  ;;
              esac
            '';
          };

          signalScript = mkSignalScript {
            inherit lib pkgs;
            host = cfg.serverTriggerHost;
            port = cfg.serverTriggerPort;
          };
        in
        {
          options.services.epic-free-games-client = {
            enable = lib.mkEnableOption "Home Manager Brave control socket and GNOME login online-signal for Epic Free Games automation";

            cdpPort = lib.mkOption {
              type = lib.types.port;
              default = 9222;
              description = "Local loopback CDP port exposed by the patched Brave browser.";
            };

            listenAddress = lib.mkOption {
              type = lib.types.str;
              example = "100.95.244.52";
              description = "Tailscale IPv4 address on this host to bind the Brave control socket.";
            };

            listenPort = lib.mkOption {
              type = lib.types.port;
              default = 19223;
              description = "TCP port for the Brave control socket (`status`, `ensure`, `release`).";
            };

            serverTriggerHost = lib.mkOption {
              type = lib.types.str;
              example = "100.97.153.5";
              description = "Skyloft Tailscale IPv4 address notified when the GNOME session starts.";
            };

            serverTriggerPort = lib.mkOption {
              type = lib.types.port;
              default = 19224;
              description = "Skyloft trigger socket TCP port.";
            };
          };

          config = lib.mkIf cfg.enable {
            # Bound to the user's active GNOME graphical session: inherits Wayland/DBus/Keyring
            # natively and stops listening when logged out.
            systemd.user = {
              sockets.epic-free-games-brave = {
                Unit = {
                  Description = "Personal Brave control socket for Epic Free Games";
                  PartOf = [ "graphical-session.target" ];
                  After = [ "graphical-session.target" ];
                };
                Socket = {
                  ListenStream = "${cfg.listenAddress}:${toString cfg.listenPort}";
                  Accept = true;
                  FreeBind = true;
                };
                Install = {
                  WantedBy = [ "graphical-session.target" ];
                };
              };

              services."epic-free-games-brave@" = {
                Unit = {
                  Description = "Personal Brave control handler for Epic Free Games";
                };
                Service = {
                  Type = "simple";
                  ExecStart = lib.getExe braveCtl;
                  StandardInput = "socket";
                  StandardOutput = "socket";
                  StandardError = "journal";
                };
              };

              services.epic-free-games-online-signal = {
                Unit = {
                  Description = "Notify skyloft Epic Free Games trigger when GNOME session starts";
                  After = [ "graphical-session.target" ];
                };
                Service = {
                  Type = "oneshot";
                  ExecStart = lib.getExe signalScript;
                };
                Install = {
                  WantedBy = [ "graphical-session.target" ];
                };
              };
            };
          };
        }
      )
    ];
  };

  flake.modules.nixos.epic-free-games-client =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.services.epic-free-games-client;
      tailscaleIface = config.services.tailscale.interfaceName;
      signalScript = mkSignalScript {
        inherit lib pkgs;
        host = cfg.serverTriggerHost;
        port = cfg.serverTriggerPort;
      };
    in
    {
      options.services.epic-free-games-client = {
        enable = lib.mkEnableOption "Epic Free Games client (Home Manager user socket + NixOS firewall & resume trigger)";

        user = lib.mkOption {
          type = lib.types.str;
          default = "yeshey";
          description = "Local desktop user whose GNOME session and Brave browser are controlled.";
        };

        cdpPort = lib.mkOption {
          type = lib.types.port;
          default = 9222;
          description = "Local loopback CDP port exposed by the patched Brave browser.";
        };

        listenAddress = lib.mkOption {
          type = lib.types.str;
          example = "100.95.244.52";
          description = "Tailscale IPv4 address on this host to bind the Home Manager Brave control socket.";
        };

        listenPort = lib.mkOption {
          type = lib.types.port;
          default = 19223;
          description = "TCP port for the Home Manager Brave control socket (`status`, `ensure`, `release`).";
        };

        allowedTailscaleClients = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          example = [ "100.97.153.5" ];
          description = "Tailscale IPv4 addresses allowed to reach the Brave control socket.";
        };

        serverTriggerHost = lib.mkOption {
          type = lib.types.str;
          example = "100.97.153.5";
          description = "Skyloft Tailscale IPv4 address notified when the user logs into GNOME or resumes from sleep.";
        };

        serverTriggerPort = lib.mkOption {
          type = lib.types.port;
          default = 19224;
          description = "Skyloft trigger socket TCP port.";
        };
      };

      config = lib.mkMerge [
        (lib.mkIf cfg.enable {
          assertions = [
            {
              assertion =
                (config.networking.firewall.enable && !config.networking.nftables.enable)
                || config.networking.nftables.enable;
              message = "services.epic-free-games-client requires either the NixOS iptables firewall or nftables to restrict access to the control port.";
            }
            {
              assertion = cfg.allowedTailscaleClients != [ ];
              message = "services.epic-free-games-client: set allowedTailscaleClients so only the Hermes server can reach the control port.";
            }
          ];

          home-manager.users.${cfg.user} = {
            imports = [ hm.epic-free-games-client ];
            services.epic-free-games-client = {
              enable = true;
              inherit (cfg)
                cdpPort
                listenAddress
                listenPort
                serverTriggerHost
                serverTriggerPort
                ;
            };
          };

          # Also advertise after waking from suspend/hibernate when already logged in.
          systemd.services.epic-free-games-resume-signal = {
            description = "Notify skyloft Epic Free Games trigger after system resume";
            wantedBy = [
              "suspend.target"
              "hibernate.target"
              "hybrid-sleep.target"
            ];
            after = [
              "suspend.target"
              "hibernate.target"
              "hybrid-sleep.target"
            ];
            serviceConfig = {
              Type = "oneshot";
              ExecStart = lib.getExe signalScript;
            };
          };
        })

        (lib.mkIf
          (cfg.enable && config.networking.firewall.enable && !config.networking.nftables.enable)
          {
            networking.firewall.extraCommands = ''
              ${lib.concatMapStrings (client: ''
                iptables -w -I nixos-fw 1 -i ${tailscaleIface} -p tcp -d ${cfg.listenAddress} --dport ${toString cfg.listenPort} -s ${client} -j ACCEPT
              '') cfg.allowedTailscaleClients}
              iptables -w -I nixos-fw ${toString (builtins.length cfg.allowedTailscaleClients + 1)} -i ${tailscaleIface} -p tcp -d ${cfg.listenAddress} --dport ${toString cfg.listenPort} -j DROP
            '';
          }
        )

        (lib.mkIf (cfg.enable && config.networking.nftables.enable) {
          networking.nftables.tables.epic-free-games-client = {
            family = "inet";
            content = ''
              chain input {
                type filter hook input priority filter - 5; policy accept;
                iifname "${tailscaleIface}" ip daddr ${cfg.listenAddress} tcp dport ${toString cfg.listenPort} ip saddr { ${lib.concatStringsSep ", " cfg.allowedTailscaleClients} } accept
                ip daddr ${cfg.listenAddress} tcp dport ${toString cfg.listenPort} drop
              }
            '';
          };
        })
      ];
    };
}
