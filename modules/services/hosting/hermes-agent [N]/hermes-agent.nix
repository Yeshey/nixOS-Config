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

      botScreenFocusHint = ''
        Browser visibility (Bot Screen): `browser_exec` starts in a background tab by default, leaving `about:blank` visible on Bot Screen. Whenever you open the browser, navigate (`goto_url` / `new_tab`), or switch tabs with `browser_exec`, ALWAYS bring your working tab to the foreground in the same call with `activate_tab(current_tab())` (or `switch_tab(tab, activate=True)`) so the user can see the active page live on Bot Screen instead of `about:blank`.
      '';

      gmailTrashHint = ''
        In Gmail, do not use `DELETE_MESSAGE` (permanent delete fails on the connector's OAuth scope); to delete emails, use `connectors__gmail__MOVE_TO_TRASH` (or `connectors__gmail__BATCH_MODIFY_MESSAGES` adding `TRASH` and removing `INBOX`).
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

        browser = {
          backend = lib.mkOption {
            type = lib.types.str;
            default = "chromium";
            description = ''
              Integrated Bot Screen browser backend (e.g. `"chromium"`, `"cloakbrowser"`,
              or any future backend module under `hermes-agent [N]/browsers/`).
            '';
          };

          executablePath = lib.mkOption {
            type = lib.types.str;
            default = "${pkgs.chromium}/bin/chromium";
            description = "Executable path launched by Hermes for its integrated Bot Screen browser (set automatically by the selected backend).";
          };

          extraArgs = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [ ];
            description = "Additional flags passed via `browser.chromium_args` to the integrated Bot Screen browser.";
          };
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
          default = "best-chat";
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
        services.hermes-agent-setup.environmentHints =
          [ gmailTrashHint ]
          ++ lib.optionals telegramConfigured [ telegramEnvHint ]
          ++ lib.optionals cfg.enableBotScreen [ botScreenFocusHint ];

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
              AGENT_BROWSER_EXECUTABLE_PATH = cfg.browser.executablePath;
              BROWSER_EXECUTABLE_PATH = cfg.browser.executablePath;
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
              executable_path = cfg.browser.executablePath;
              headed = cfg.enableBotScreen;
              # Keep the per-profile Bot Desktop cookie jar for every launch, even when
              # the screen is not up yet (same path desktop_profile.profile_dir() uses).
              user_data_dir = "bot-desktop/browser-profile";
              # Opt out of Blink's AutomationControlled feature so navigator.webdriver is
              # false; reduces obvious bot fingerprints on sites with Cloudflare Turnstile.
              chromium_args = [ "--disable-blink-features=AutomationControlled" ] ++ cfg.browser.extraArgs;
            };

            approvals.mode = "off";

            # Compact earlier than the default 75% small-context floor (~192K on
            # 256K fallback) so long chats don't overwhelm free OmniRoute providers'
            # TPM limits or fail over into 64K-context models.
            compression = {
              enabled = true;
              threshold_tokens = 45000;
              idle_compact_after_seconds = 1800;
              proactive_prune_tokens = 28000;
              protect_first_n = 0;
              protect_last_n = 12;
            };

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
