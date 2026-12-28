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
      cdpUrl = "http://127.0.0.1:${toString pcfg.localPort}";

      # Remove legacy browse MCP entries and any previously pinned browser.cdp_url
      # so Hermes's normal browser tools always use its own integrated Bot Screen
      # Chromium while personal Brave lives in the dedicated personal_browser MCP.
      cleanLegacyBrowseConfig = pkgs.writeScript "hermes-clean-legacy-browser-config" ''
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
            if not isinstance(data, dict):
                continue

            changed = False
            servers = data.get("mcp_servers")
            if isinstance(servers, dict) and "browse" in servers:
                del servers["browse"]
                if not servers:
                    del data["mcp_servers"]
                changed = True

            browser = data.get("browser")
            if isinstance(browser, dict) and "cdp_url" in browser:
                del browser["cdp_url"]
                changed = True

            if not changed:
                continue

            tmp = path.with_name(path.name + ".tmp")
            with tmp.open("w") as f:
                yaml.dump(data, f)
            tmp.chmod(path.stat().st_mode & 0o777)
            tmp.replace(path)
      '';

      # Thin stdio MCP wrapper around Hermes's bundled browser-harness-mcp that
      # pins an isolated daemon to the personal Brave CDP proxy and fails fast
      # with a clear offline error when Brave on the remote host is unreachable.
      personalBrowserMcp = pkgs.writeScript "hermes-personal-browser-mcp" ''
        #!${hermesCfg.package.hermesVenv}/bin/python3
        import os
        import urllib.request

        cdp_url = os.environ.get("BU_CDP_URL", ${builtins.toJSON cdpUrl}).rstrip("/")
        remote_host = os.environ.get("PERSONAL_BROWSER_HOST", ${builtins.toJSON pcfg.remoteHost})
        os.environ["BU_CDP_URL"] = cdp_url
        os.environ.setdefault("BU_NAME", "personal-brave")

        import mcp_server
        from mcp.server.mcpserver.exceptions import ToolError

        _orig_ensure_daemon = mcp_server.ensure_daemon

        def _checked_ensure_daemon(*args, **kwargs):
            try:
                with urllib.request.urlopen(f"{cdp_url}/json/version", timeout=2.5) as resp:
                    if resp.status != 200:
                        raise RuntimeError(f"HTTP {resp.status}")
            except Exception as exc:
                raise ToolError(
                    f"The user's personal Brave browser ({remote_host}) is currently offline or unreachable ({exc}). "
                    "Do not silently switch to another browser unless the user asks; tell the user their personal browser is offline."
                ) from None
            return _orig_ensure_daemon(*args, **kwargs)

        mcp_server.ensure_daemon = _checked_ensure_daemon
        mcp_server.main()
      '';

      personalBrowserSkill = ''
        ---
        name: personal-browser
        description: Optional access to the user's personal Brave browser on hyrulecastle via the personal_browser MCP server. Prefer Hermes's own integrated browser unless explicitly asked.
        ---

        # Personal Browser (Brave on hyrulecastle)

        You have **two separate browsers** available:
        1. **Your own integrated browser (`browser_exec`, `browser_vault`, etc.)** — your local Chromium inside Bot Screen. **Always prefer this browser** for general browsing, research, and agent tasks.
        2. **The user's personal Brave browser (`personal_browser` MCP server)** — attaches over Tailscale to the user's personal Brave on `hyrulecastle` with their existing logged-in sessions.

        ## When to use `personal_browser` MCP
        - Only when the user explicitly asks you to use *their* personal browser / Brave, or when a specific routine explicitly instructs you to use it.
        - Do **not** default to or prioritize the user's personal browser over your own integrated browser.

        ## Rules
        - **Never disturb existing user tabs.** Open your own tab with `browser_new_tab` and close only the tab(s) you opened with `browser_close_tab` when done.
        - **Offline handling:** If a `personal_browser` MCP tool reports that the user's personal Brave browser is offline or unreachable, stop and tell the user their personal Brave browser is offline (unless the user explicitly asks you to use your integrated browser instead).
      '';

      personalBrowserEnvHint = ''
        You have two browser options:
        - Your own integrated browser (`browser_exec`, `browser_vault`) running in Bot Screen — **prefer this browser by default** for all normal browsing and tasks.
        - The user's personal Brave browser via the `personal_browser` MCP server (see the `personal-browser` skill) — do not prioritize it; only use it when the user explicitly asks for their personal browser or a routine explicitly specifies it. If it reports offline, tell the user.
      '';
    in
    {
      options.services.hermes-agent-setup.personalBrowser = {
        enable = lib.mkEnableOption "Expose the user's personal Brave browser over CDP via a dedicated personal_browser MCP server";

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

        services.hermes-agent = {
          hermesHomeFiles = {
            "skills/personal-browser/SKILL.md" = personalBrowserSkill;
          };
          settings.mcp_servers.personal_browser = {
            command = "${personalBrowserMcp}";
            args = [ ];
            env = {
              BU_CDP_URL = cdpUrl;
              BU_NAME = "personal-brave";
              PERSONAL_BROWSER_HOST = pcfg.remoteHost;
            };
            enabled = true;
          };
        };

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
