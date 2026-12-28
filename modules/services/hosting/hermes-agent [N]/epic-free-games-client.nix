{ ... }:
{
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

      signalScript = pkgs.writeShellApplication {
        name = "epic-free-games-online-signal";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.curl
        ];
        text = ''
          set -euo pipefail
          url=${lib.escapeShellArg cfg.serverTriggerUrl}
          # Retry for up to ~2 minutes while Wi-Fi / Tailscale comes up after login or resume.
          for _ in $(seq 1 12); do
            if curl -fsS --max-time 5 -X POST "$url" >/dev/null 2>&1; then
              exit 0
            fi
            sleep 10
          done
          exit 0
        '';
      };
    in
    {
      options.services.epic-free-games-client = {
        enable = lib.mkEnableOption "Hyrulecastle client control daemon and login online-signal for Epic Free Games automation";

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
          description = "Tailscale IPv4 address on this host to bind the control daemon.";
        };

        listenPort = lib.mkOption {
          type = lib.types.port;
          default = 19223;
          description = "TCP port for the client control HTTP API (`/status`, `/brave/ensure`, `/brave/release`).";
        };

        allowedTailscaleClients = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          example = [ "100.97.153.5" ];
          description = "Tailscale IPv4 addresses allowed to call the client control HTTP API.";
        };

        serverTriggerUrl = lib.mkOption {
          type = lib.types.str;
          example = "http://100.97.153.5:19224/trigger";
          description = "Skyloft trigger endpoint notified when the user logs into GNOME or resumes from sleep.";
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

          systemd.services.epic-free-games-client = {
            description = "Epic Free Games client control daemon (GNOME session probe & on-demand Brave launcher)";
            wantedBy = [ "multi-user.target" ];
            after = [ "network.target" ];
            path = [
              pkgs.coreutils
              pkgs.procps
              pkgs.systemd
              pkgs.util-linux
            ];
            environment = {
              EPIC_CLIENT_LISTEN_HOST = cfg.listenAddress;
              EPIC_CLIENT_LISTEN_PORT = toString cfg.listenPort;
              EPIC_CLIENT_USER = cfg.user;
              EPIC_CLIENT_CDP_PORT = toString cfg.cdpPort;
            };
            serviceConfig = {
              Type = "simple";
              ExecStart = "${pkgs.python3}/bin/python3 ${./_epic/client_control.py}";
              RuntimeDirectory = "epic-free-games-client";
              Restart = "always";
              RestartSec = 3;
            };
          };

          # Advertise to skyloft as soon as the user logs into their GNOME graphical session.
          systemd.user.services.epic-free-games-online-signal = {
            description = "Notify skyloft Epic Free Games trigger when GNOME session starts";
            wantedBy = [ "graphical-session.target" ];
            after = [ "graphical-session.target" ];
            unitConfig.ConditionUser = cfg.user;
            serviceConfig = {
              Type = "oneshot";
              ExecStart = lib.getExe signalScript;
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
