{ inputs, ... }:
{
  flake.modules.nixos.hermes-agent =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.services.hermes-agent-setup;
      bcfg = cfg.browse;
      hermesCfg = config.services.hermes-agent;
      browsePkg = inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}.opencode-browse;
      proxyBin = "${pkgs.systemd}/lib/systemd/systemd-socket-proxyd";

      # Convenience CLI for running `browse status`, `browse pair`, `browse firefox --webext`,
      # etc. against the `hermes` service user's relay state under `/var/lib/hermes`.
      hermesBrowseCli = pkgs.writeShellApplication {
        name = "hermes-browse";
        runtimeInputs = [ pkgs.sudo ];
        text = ''
          exec sudo -u ${lib.escapeShellArg hermesCfg.user} \
            HOME=${lib.escapeShellArg hermesCfg.stateDir} \
            OPENCODE_BROWSER_PORT=${toString bcfg.port} \
            OPENCODE_BROWSER_AUTO_UPDATE=off \
            OPENCODE_BROWSER_NO_OPEN=1 \
            ${lib.getExe browsePkg} "$@"
        '';
      };

      personalBrowserEnvHint = ''
        The `browse` MCP server connects to the user's personal browser (Floorp on hyrulecastle over Tailscale, with their logged-in sessions and extensions).
        When the user asks you to inspect, open, or act in their personal browser/tabs, use the `browse` MCP tools (`status`, `tabs`, `execute`, etc.).
        Check `status` first if unsure whether their browser is currently online and paired.
      '';
    in
    {
      options.services.hermes-agent-setup.browse = {
        enable = lib.mkEnableOption "OpenCode Browse MCP server and local relay for Hermes Agent";

        port = lib.mkOption {
          type = lib.types.port;
          default = 19988;
          description = "Loopback TCP port for the OpenCode Browse relay (`OPENCODE_BROWSER_PORT`).";
        };

        tools = lib.mkOption {
          type = lib.types.enum [
            "default"
            "plain"
            "execute"
            "all"
          ];
          default = "default";
          description = ''
            Tool surface passed to `browse mcp`:
            - "default": `execute`, `status`, `tabs` (Playwright-style JS execution; compact context)
            - "plain": individual tools (`navigate`, `click`, `snapshot`, ...)
            - "execute": same as default
            - "all": both `execute` and all individual tools
          '';
        };

        tailscaleBindAddress = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          example = "100.97.153.5";
          description = ''
            Optional Tailscale IPv4 address on this host to expose a loopback-bridging
            `systemd-socket-proxyd` listener forwarding `<tailscaleBindAddress>:<port>` to
            `127.0.0.1:<port>`. Required for remote Gecko/Firefox-based WebExtension
            connections (e.g. Floorp) over Tailscale because both the add-on
            (`parseLocalAddress`) and `browse-relay` (`upgrade_firefox_extension`)
            enforce loopback peers.
          '';
        };

        allowedTailscaleClients = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          example = [ "100.95.244.52" ];
          description = ''
            Optional list of Tailscale client IPv4 addresses allowed to reach
            `tailscaleBindAddress:port`. When non-empty, an nftables filter rule drops
            connections from any other source (including other/shared tailnet nodes).
          '';
        };
      };

      config = lib.mkIf (cfg.enable && bcfg.enable) (
        lib.mkMerge [
          {
            services.hermes-agent-setup.environmentHints = [ personalBrowserEnvHint ];

            environment.systemPackages = [
              browsePkg
              hermesBrowseCli
            ];

            services.hermes-agent = {
              extraPackages = [ browsePkg ];
              settings.mcp_servers.browse = {
                command = lib.getExe browsePkg;
                args = [ "mcp" ] ++ lib.optionals (bcfg.tools != "default") [ "--tools" bcfg.tools ];
                env = {
                  OPENCODE_BROWSER_PORT = toString bcfg.port;
                  OPENCODE_BROWSER_AUTO_UPDATE = "off";
                };
                enabled = true;
              };
            };

            systemd.services.hermes-browse-relay = {
              description = "OpenCode Browse local relay for Hermes Agent";
              wantedBy = [ "multi-user.target" ];
              after = [
                "local-fs.target"
                "network.target"
                "systemd-tmpfiles-setup.service"
              ];
              before = [ "hermes-agent.service" ];
              environment = {
                HOME = hermesCfg.stateDir;
                OPENCODE_BROWSER_PORT = toString bcfg.port;
                OPENCODE_BROWSER_AUTO_UPDATE = "off";
                OPENCODE_BROWSER_FIREFOX_DISCOVERY = "0";
              };
              serviceConfig = {
                Type = "simple";
                User = hermesCfg.user;
                Group = hermesCfg.group;
                ExecStart = "${lib.getExe browsePkg} serve";
                Restart = "always";
                RestartSec = 3;
                UMask = "0007";
                NoNewPrivileges = true;
                PrivateTmp = true;
                ProtectSystem = "strict";
                ReadWritePaths = [ hermesCfg.stateDir ];
              };
            };

            systemd.services.hermes-agent = {
              after = [ "hermes-browse-relay.service" ];
              wants = [ "hermes-browse-relay.service" ];
            };
          }

          (lib.mkIf (bcfg.tailscaleBindAddress != null) {
            systemd.sockets.hermes-browse-tailscale-proxy = {
              description = "Tailscale loopback bridge socket for Hermes OpenCode Browse relay";
              wantedBy = [ "sockets.target" ];
              listenStreams = [ "${bcfg.tailscaleBindAddress}:${toString bcfg.port}" ];
              socketConfig = {
                # Allows binding the Tailscale IP cleanly at boot before tailscaled assigns it.
                FreeBind = true;
              };
            };

            systemd.services.hermes-browse-tailscale-proxy = {
              description = "Tailscale loopback bridge for Hermes OpenCode Browse relay";
              requires = [
                "hermes-browse-tailscale-proxy.socket"
                "hermes-browse-relay.service"
              ];
              after = [
                "hermes-browse-tailscale-proxy.socket"
                "hermes-browse-relay.service"
              ];
              serviceConfig = {
                ExecStart = "${proxyBin} --exit-idle-time=infinity 127.0.0.1:${toString bcfg.port}";
                DynamicUser = true;
                PrivateTmp = true;
                NoNewPrivileges = true;
                ProtectSystem = "strict";
                ProtectHome = true;
              };
            };
          })

          (lib.mkIf (bcfg.tailscaleBindAddress != null && bcfg.allowedTailscaleClients != [ ]) {
            networking.nftables.enable = true;
            networking.nftables.tables.hermes-browse-relay = {
              family = "inet";
              content = ''
                chain input {
                  type filter hook input priority filter - 5; policy accept;
                  iifname "${config.services.tailscale.interfaceName}" ip daddr ${bcfg.tailscaleBindAddress} tcp dport ${toString bcfg.port} ip saddr { ${lib.concatStringsSep ", " bcfg.allowedTailscaleClients} } accept
                  ip daddr ${bcfg.tailscaleBindAddress} tcp dport ${toString bcfg.port} drop
                }
              '';
            };
          })
        ]
      );
    };

  flake.modules.nixos.hermes-browse-client =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.services.hermes-browse-client;
      proxyBin = "${pkgs.systemd}/lib/systemd/systemd-socket-proxyd";
    in
    {
      options.services.hermes-browse-client = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = ''
            Forward `127.0.0.1:<localPort>` over Tailscale to a remote Hermes host's
            OpenCode Browse relay (`<relayHost>:<relayPort>`). Needed so Gecko/Firefox-based
            browsers (such as Floorp) running the OpenCode Browse WebExtension (which strictly
            requires a loopback relay address) can connect seamlessly over Tailscale.
          '';
        };

        relayHost = lib.mkOption {
          type = lib.types.str;
          example = "100.97.153.5";
          description = "Tailscale IP or hostname of the remote Hermes host running the browse relay bridge.";
        };

        relayPort = lib.mkOption {
          type = lib.types.port;
          default = 19988;
          description = "TCP port on `relayHost` exposing the browse relay bridge.";
        };

        localPort = lib.mkOption {
          type = lib.types.port;
          default = 19988;
          description = "Local loopback TCP port to listen on for the browser extension.";
        };
      };

      config = lib.mkIf cfg.enable {
        systemd.sockets.hermes-browse-proxy = {
          description = "Local loopback proxy socket for remote Hermes OpenCode Browse relay";
          wantedBy = [ "sockets.target" ];
          listenStreams = [ "127.0.0.1:${toString cfg.localPort}" ];
        };

        systemd.services.hermes-browse-proxy = {
          description = "Local loopback proxy to remote Hermes OpenCode Browse relay";
          requires = [ "hermes-browse-proxy.socket" ];
          after = [
            "hermes-browse-proxy.socket"
            "network.target"
          ];
          serviceConfig = {
            ExecStart = "${proxyBin} --exit-idle-time=infinity ${cfg.relayHost}:${toString cfg.relayPort}";
            DynamicUser = true;
            PrivateTmp = true;
            NoNewPrivileges = true;
            ProtectSystem = "strict";
            ProtectHome = true;
          };
        };
      };
    };
}
