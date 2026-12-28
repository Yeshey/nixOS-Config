{ ... }:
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
      pcfg = cfg.personalBrowser;
      hermesCfg = config.services.hermes-agent;
      hermesHome = "${hermesCfg.stateDir}/.hermes";
      proxyBin = "${pkgs.systemd}/lib/systemd/systemd-socket-proxyd";

      # Drop the legacy OpenCode Browse MCP server entry that older configurations
      # persisted into the root and per-profile config.yaml files. Nix config
      # deep-merges, so removing it from the module settings alone leaves it on disk.
      cleanLegacyBrowseConfig = pkgs.writeScript "hermes-remove-legacy-browse-mcp" ''
        #!${pkgs.python3.withPackages (ps: [ ps.ruamel-yaml ])}/bin/python3
        import sys
        from pathlib import Path
        from ruamel.yaml import YAML

        home = Path(sys.argv[1])
        paths = [home / "config.yaml"] + sorted((home / "profiles").glob("*/config.yaml"))

        yaml = YAML(typ="safe", pure=True)
        yaml.version = (1, 1)
        for path in paths:
            if not path.exists():
                continue

            with path.open() as f:
                data = yaml.load(f)

            servers = data.get("mcp_servers") if isinstance(data, dict) else None
            if not isinstance(servers, dict) or "browse" not in servers:
                continue

            del servers["browse"]
            if not servers:
                del data["mcp_servers"]

            tmp = path.with_name(path.name + ".tmp")
            with tmp.open("w") as f:
                yaml.dump(data, f)
            tmp.chmod(path.stat().st_mode & 0o777)
            tmp.replace(path)
      '';

      personalBrowserEnvHint = ''
        The browser tools (`browser_exec`, `browser_vault`, etc.) attach over CDP to the user's personal Brave browser running on hyrulecastle over Tailscale, with their logged-in sessions and saved credentials.
        Do not launch or fall back to any other browser or local Chromium. If the personal Brave CDP endpoint is unreachable, stop and tell the user that Brave on hyrulecastle is currently offline.
      '';
    in
    {
      options.services.hermes-agent-setup.personalBrowser = {
        enable = lib.mkEnableOption "Connect Hermes Agent browser tools to the user's personal Brave browser over CDP";

        remoteHost = lib.mkOption {
          type = lib.types.str;
          example = "100.95.244.52";
          description = "Tailscale IP or hostname of the host running the user's personal Brave with remote debugging enabled.";
        };

        remotePort = lib.mkOption {
          type = lib.types.port;
          default = 9222;
          description = "TCP port on `remoteHost` exposing the personal Brave CDP endpoint.";
        };

        localPort = lib.mkOption {
          type = lib.types.port;
          default = 9222;
          description = "Local loopback TCP port to listen on for the CDP proxy to the personal browser.";
        };
      };

      config = lib.mkIf (cfg.enable && pcfg.enable) {
        services.hermes-agent-setup.environmentHints = [ personalBrowserEnvHint ];

        # Pin browser.cdp_url in Hermes' managed scope so every profile (including
        # profiles created in the Webapp UI) attaches to the personal Brave and
        # cannot be configured to launch a local browser instead.
        environment.etc."hermes/config.yaml" = {
          mode = "0644";
          text = ''
            # Managed by NixOS: browser tools attach to the personal Brave CDP proxy.
            browser:
              cdp_url: http://127.0.0.1:${toString pcfg.localPort}
          '';
        };

        services.hermes-agent.settings.browser.cdp_url = "http://127.0.0.1:${toString pcfg.localPort}";

        systemd.sockets.hermes-personal-browser-proxy = {
          description = "Local loopback CDP proxy socket for the user's personal Brave browser";
          wantedBy = [ "sockets.target" ];
          listenStreams = [ "127.0.0.1:${toString pcfg.localPort}" ];
        };

        systemd.services.hermes-personal-browser-proxy = {
          description = "Local loopback CDP proxy to the user's personal Brave browser over Tailscale";
          requires = [ "hermes-personal-browser-proxy.socket" ];
          after = [
            "hermes-personal-browser-proxy.socket"
            "network.target"
          ];
          serviceConfig = {
            ExecStart = "${proxyBin} --exit-idle-time=infinity ${pcfg.remoteHost}:${toString pcfg.remotePort}";
            DynamicUser = true;
            PrivateTmp = true;
            NoNewPrivileges = true;
            ProtectSystem = "strict";
            ProtectHome = true;
          };
        };

        systemd.services.hermes-agent = {
          preStart = lib.mkBefore ''
            if [ -d ${lib.escapeShellArg hermesHome} ]; then
              ${cleanLegacyBrowseConfig} ${lib.escapeShellArg hermesHome}
            fi
          '';
        };
      };
    };
}
