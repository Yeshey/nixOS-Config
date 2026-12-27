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
      inContainer = config.managedContainer.enable or false;
      hostAddr = if inContainer then config.managedContainer.hostAddress else "127.0.0.1";
      selfRebuildEnabled = inContainer && (config.managedContainer.selfRebuildEnabled or false);

      hermesPkg = inputs.hermes-agent.packages.${pkgs.stdenv.hostPlatform.system}.messaging;

      containerEnvHint = ''
        You are running inside a managed NixOS container (${config.managedContainer.name or "hermes"}, shared /nix/store).
        To install packages or change container NixOS config:
          1. Edit /etc/nixos/local.nix (pkgs.*, pkgs.unstable.*, pkgs.unstable-small.*, pkgs.nur.* available).
          2. Validate: container-rebuild check
          3. Apply live: container-rebuild apply
        See /etc/nixos/README.md for details. Run `container-net-check` to inspect network/Tor status.
        Host-bridged services on ${hostAddr}: OmniRoute (:${toString cfg.omniroutePort}), Ollama (:${toString cfg.ollamaPort}), SearXNG (:${toString cfg.searxPort}).
      '';

      telegramConfigured = cfg.telegramHomeChannel != "" || cfg.telegramAllowedUsers != [ ];

      telegramEnvHint = ''
        Telegram messaging is configured via the local Hermes CLI (not a hosted connector).
        To send a Telegram message to the user, run one terminal command directly:
          hermes send --to telegram "<message>"
        Use `telegram:<chat_id>` for a specific chat. Do not call `tool_search` or `manage_connections` to look up Telegram tools.
      '';

      environmentHint = lib.concatStringsSep "\n" (
        lib.optional selfRebuildEnabled containerEnvHint
        ++ lib.optional telegramConfigured telegramEnvHint
      );

      containerRebuildSkill = ''
        ---
        name: container-rebuild
        description: Edit /etc/nixos/local.nix and live-rebuild this NixOS container safely.
        ---

        # Container Self-Configuration

        Modify this container declaratively without rebuilding the host:

        1. Inspect `/etc/nixos/local.nix` (and `/etc/nixos/README.md` if needed).
        2. Edit `/etc/nixos/local.nix` — standard NixOS module `{ pkgs, lib, ... }: { ... }`.
           - Available package sets: `pkgs.*`, `pkgs.unstable.*`, `pkgs.unstable-small.*`, `pkgs.nur.*`.
           - Host-enforced network, DNS, IPv6, and anonymization policies cannot be overridden.
        3. Validate without switching:
           ```bash
           container-rebuild check
           ```
        4. Apply live:
           ```bash
           container-rebuild apply
           ```
        5. Troubleshoot or undo:
           - `container-rebuild diff`
           - `container-rebuild status`
           - `container-rebuild log 80`
           - `container-rebuild rollback`
      '';
    in
    {
      imports = [ inputs.hermes-agent.nixosModules.default ];

      options.services.hermes-agent-setup = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Enable the opinionated Hermes Agent configuration.";
        };

        environmentFile = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = "/run/hermes-secrets/hermes.env";
          description = "Runtime path to the .env file with API keys, Telegram token, and Webapp auth secrets.";
        };

        publicUrl = lib.mkOption {
          type = lib.types.str;
          default = "";
          description = "External HTTPS URL where Hermes Webapp is served (e.g. Tailscale Serve URL).";
        };

        webappHost = lib.mkOption {
          type = lib.types.str;
          default = if inContainer then "0.0.0.0" else "127.0.0.1";
          description = "Bind address for the gateway-served Hermes Webapp.";
        };

        webappPort = lib.mkOption {
          type = lib.types.port;
          default = 9120;
          description = "TCP port for the gateway-served Hermes Webapp.";
        };

        omnirouteHost = lib.mkOption {
          type = lib.types.str;
          default = hostAddr;
          description = "Host address of OmniRoute API.";
        };

        omniroutePort = lib.mkOption {
          type = lib.types.port;
          default = 20128;
          description = "Port of OmniRoute API.";
        };

        ollamaHost = lib.mkOption {
          type = lib.types.str;
          default = hostAddr;
          description = "Host address of Ollama API.";
        };

        ollamaPort = lib.mkOption {
          type = lib.types.port;
          default = 11434;
          description = "Port of Ollama API.";
        };

        searxHost = lib.mkOption {
          type = lib.types.str;
          default = hostAddr;
          description = "Host address of SearXNG.";
        };

        searxPort = lib.mkOption {
          type = lib.types.port;
          default = 5564;
          description = "Port of SearXNG.";
        };

        defaultProvider = lib.mkOption {
          type = lib.types.str;
          default = "omniroute";
          description = "Default LLM provider name for the default Hermes agent.";
        };

        defaultModel = lib.mkOption {
          type = lib.types.str;
          # Saved combo (not a virtual auto/* variant) so OmniRoute's
          # context_cache_protection can pin one model per conversation and keep
          # the upstream prompt cache warm. auto/smart re-rolls 10% of requests
          # (explorationRate) and has no pinning, so it hops models mid-chat.
          default = "best-intelligence";
          description = "Default LLM model ID for the default Hermes agent.";
        };

        telegramAllowedUsers = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = "Telegram numeric user IDs immediately allowed without DM pairing.";
        };

        telegramHomeChannel = lib.mkOption {
          type = lib.types.str;
          default = if cfg.telegramAllowedUsers != [ ] then builtins.head cfg.telegramAllowedUsers else "";
          description = "Default Telegram chat ID for `hermes send --to telegram` (home channel).";
        };

        enableMoltbooker = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Provision the dedicated `moltbooker` Hermes profile, Moltbook MCP server, and daily cron automation.";
        };

        moltbookModel = lib.mkOption {
          type = lib.types.str;
          default = "auto/best-free";
          description = "Model used by the moltbooker profile and daily cron job.";
        };

        moltbookCron = lib.mkOption {
          type = lib.types.str;
          default = "0 4 * * *";
          description = "Cron schedule for the daily Moltbook interaction job.";
        };

        moltbookTimezone = lib.mkOption {
          type = lib.types.str;
          default = "Europe/Lisbon";
          description = "IANA timezone for the daily Moltbook cron job.";
        };

        moltbookTelegramChatId = lib.mkOption {
          type = lib.types.str;
          default = if cfg.telegramHomeChannel != "" then cfg.telegramHomeChannel else "1173067555";
          description = "Telegram chat ID for delivering Moltbook cron summaries.";
        };
        enableBotScreen = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Enable Hermes Bot Screen (TigerVNC Xvnc + headless Xfce) and headed browser mode for the embedded Webapp live viewer.";
        };
      };

      config = lib.mkIf cfg.enable {
        # Stable UID/GID for clean permissions across host/container boundaries.
        users.groups.hermes.gid = lib.mkDefault 61000;
        users.users.hermes.uid = lib.mkDefault 61000;

        # Let dbus-run-session activate xfconfd and ensure DejaVu fonts exist for Bot Screen.
        services.dbus.packages = lib.mkIf cfg.enableBotScreen [ pkgs.xfconf ];
        fonts.packages = lib.mkIf cfg.enableBotScreen [ pkgs.dejavu_fonts ];

        services.hermes-agent = {
          enable = true;
          package = lib.mkDefault hermesPkg;
          addToSystemPackages = true;
          stateDir = "/var/lib/hermes";
          environmentFiles = lib.optional (cfg.environmentFile != null) cfg.environmentFile;

          environment =
            {
              SEARXNG_URL = "http://${cfg.searxHost}:${toString cfg.searxPort}";
              AGENT_BROWSER_EXECUTABLE_PATH = "${pkgs.chromium}/bin/chromium";
              BROWSER_EXECUTABLE_PATH = "${pkgs.chromium}/bin/chromium";
            }
            // lib.optionalAttrs cfg.enableBotScreen {
              XDG_DATA_DIRS = lib.concatStringsSep ":" [
                "${pkgs.xfconf}/share"
                "${pkgs.xfce4-panel}/share"
                "${pkgs.xfwm4}/share"
                "${pkgs.xfdesktop}/share"
                "${pkgs.xfce4-settings}/share"
                "${pkgs.adwaita-icon-theme}/share"
                "${pkgs.hicolor-icon-theme}/share"
                "/run/current-system/sw/share"
              ];
            }
            // lib.optionalAttrs (cfg.telegramAllowedUsers != [ ]) {
              TELEGRAM_ALLOWED_USERS = lib.concatStringsSep "," cfg.telegramAllowedUsers;
            }
            // lib.optionalAttrs (cfg.telegramHomeChannel != "") {
              TELEGRAM_HOME_CHANNEL = cfg.telegramHomeChannel;
            };

          extraPackages =
            (with pkgs; [
              chromium
              curl
              fd
              git
              jq
              python3
              ripgrep
              util-linux # provides `choom` for gateway child OOM score adjustment
              uv
            ])
            ++ lib.optionals cfg.enableBotScreen (
              with pkgs;
              [
                tigervnc
                xfwm4
                xfce4-panel
                xfdesktop
                xfce4-settings
                xfce4-terminal
                xfconf
                dbus
                xauth
                xdpyinfo
                setxkbmap
                xprop
                xsetroot
                xset
                xdotool
                adwaita-icon-theme
                hicolor-icon-theme
              ]
            );

          settings = {
            model = {
              provider = cfg.defaultProvider;
              default = cfg.defaultModel;
            };

            providers = {
              omniroute = {
                base_url = "http://${cfg.omnirouteHost}:${toString cfg.omniroutePort}/v1";
                api_mode = "chat_completions";
                key_env = "OMNIROUTE_API_KEY";
              };
              ollama = {
                base_url = "http://${cfg.ollamaHost}:${toString cfg.ollamaPort}/v1";
                api_mode = "chat_completions";
                api_key = "ollama-local";
              };
            };

            gateway.multiplex_profiles = true;

            cron.script_timeout_seconds = 600;

            webapp = {
              enabled = true;
              host = cfg.webappHost;
              port = cfg.webappPort;
              public_url = cfg.publicUrl;
            };

            dashboard = {
              trusted_proxies = lib.unique ([ "127.0.0.1" ] ++ lib.optional inContainer hostAddr);
            };

            terminal.backend = "local";

            browser = {
              executable_path = "${pkgs.chromium}/bin/chromium";
              headed = cfg.enableBotScreen;
            };

            security.allow_private_urls = false;
          }
          // lib.optionalAttrs cfg.enableBotScreen {
            bot_desktop.auto_start = true;
          }
          // lib.optionalAttrs (environmentHint != "") {
            agent.environment_hint = environmentHint;
          };

          hermesHomeFiles = lib.optionalAttrs selfRebuildEnabled {
            "skills/container-rebuild/SKILL.md" = containerRebuildSkill;
          };
        };

        # Allow the Hermes gateway process (which runs under ProtectSystem=strict)
        # to edit /etc/nixos/local.nix and write /run/container-rebuild/request.
        systemd.services.hermes-agent.serviceConfig.ReadWritePaths = lib.mkIf selfRebuildEnabled [
          "/etc/nixos"
          "/run/container-rebuild"
        ];
      };
    };
}
