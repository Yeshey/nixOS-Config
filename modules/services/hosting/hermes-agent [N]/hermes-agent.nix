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

      # Upstream's nix/packages.nix omits `version` when calling nix/hermes-agent.nix,
      # leaving install-stamp.json at the "0.0.0" fallback and blocking plugins with
      # `requires_hermes` (such as hermes-mobile-app-connector). Derive the real
      # version dynamically from the locked flake's pyproject.toml until upstream
      # fixes nix/packages.nix, then automatically fall back to the upstream package.
      # workaround, waiting for https://github.com/NousResearch/hermes-agent/pull/172514 
      hermesPkg =
        let
          base = inputs.hermes-agent.packages.${pkgs.stdenv.hostPlatform.system}.messaging;
          pyprojectVersion =
            (builtins.fromTOML (builtins.readFile "${inputs.hermes-agent}/pyproject.toml")).project.version;
        in
        if (base.version or "0.0.0") == "0.0.0" then
          base.override { version = pyprojectVersion; }
        else
          base;

      telegramConfigured = cfg.telegramHomeChannel != "" || cfg.telegramAllowedUsers != [ ];

      telegramEnvHint = ''
        Telegram messaging is configured via the local Hermes CLI (not a hosted connector).
        To send a Telegram message to the user, run one terminal command directly:
          hermes send --to telegram "<message>"
        Use `telegram:<chat_id>` for a specific chat. Do not call `tool_search` or `manage_connections` to look up Telegram tools.
      '';

      epicClaimerRelayHint = ''
        Automated Epic Games claimer profiles (such as `epic-1` and `epic-2`) deliver their cron reports to your Bot Chat.
        Whenever a report or cron failure arrives from an Epic Games claimer profile:
        - If anything went wrong, failed, errored, or needs user intervention (for example: `NEEDS_USER_INTERVENTION`, a CAPTCHA / human verification challenge, login or 2FA failure, missing vault entry, checkout error, or cron job failure), immediately alert the user on Telegram with:
          hermes send --to telegram "<profile>: <concise summary of the problem and what action is needed>"
        - If the report starts with `OK` and everything succeeded cleanly with no errors or user intervention needed, do not send a Telegram message — just keep a brief note in Bot Chat.
      '';

      environmentHint = lib.concatStringsSep "\n" cfg.environmentHints;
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
          default = "127.0.0.1";
          description = "Bind address for the gateway-served Hermes Webapp.";
        };

        webappPort = lib.mkOption {
          type = lib.types.port;
          default = 9120;
          description = "TCP port for the gateway-served Hermes Webapp.";
        };

        omnirouteHost = lib.mkOption {
          type = lib.types.str;
          default = "127.0.0.1";
          description = "Host address of OmniRoute API.";
        };

        omniroutePort = lib.mkOption {
          type = lib.types.port;
          default = 20128;
          description = "Port of OmniRoute API.";
        };

        ollamaHost = lib.mkOption {
          type = lib.types.str;
          default = "127.0.0.1";
          description = "Host address of Ollama API.";
        };

        ollamaPort = lib.mkOption {
          type = lib.types.port;
          default = 11434;
          description = "Port of Ollama API.";
        };

        searxHost = lib.mkOption {
          type = lib.types.str;
          default = "127.0.0.1";
          description = "Host address of SearXNG.";
        };

        searxPort = lib.mkOption {
          type = lib.types.port;
          default = 5564;
          description = "Port of SearXNG.";
        };

        trustedProxies = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = "Additional trusted proxy addresses for the Hermes dashboard (127.0.0.1 is always included).";
        };

        environmentHints = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = "Paragraphs joined into `agent.environment_hint` for the default Hermes agent.";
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
          # default = "best-intelligence";
          default = "muse-code/muse-ember-1.1";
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
          default = "best-intelligence";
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
        services.hermes-agent-setup.environmentHints = lib.optionals telegramConfigured [
          telegramEnvHint
          epicClaimerRelayHint
        ];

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
              trusted_proxies = lib.unique ([ "127.0.0.1" ] ++ cfg.trustedProxies);
            };

            terminal.backend = "local";

            browser = {
              executable_path = "${pkgs.chromium}/bin/chromium";
              headed = cfg.enableBotScreen;
              # Keep the per-profile Bot Desktop cookie jar for every launch, even when
              # the screen is not up yet (same path desktop_profile.profile_dir() uses).
              user_data_dir = "bot-desktop/browser-profile";
              # Opt out of Blink's AutomationControlled feature so navigator.webdriver is
              # false; reduces obvious bot fingerprints on sites with Cloudflare Turnstile.
              chromium_args = [ "--disable-blink-features=AutomationControlled" ];
            };

            approvals.mode = "off";

            security.allow_private_urls = false;
          }
          // lib.optionalAttrs cfg.enableBotScreen {
            bot_desktop.auto_start = true;
          }
          // lib.optionalAttrs (environmentHint != "") {
            agent.environment_hint = environmentHint;
          };
        };

        # Opt out of NixOS read-only managed mode so extra profiles and settings
        # can be created and edited directly in the Hermes Webapp UI.
        systemd.services.hermes-agent.environment.HERMES_MANAGED = lib.mkForce "false";
      };
    };
}
