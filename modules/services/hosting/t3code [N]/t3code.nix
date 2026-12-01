# to exclude the worst and biggest tools
# --exclude-tools mcp__t3-code__t3_thread_*,mcp__t3-code__t3_project_*,mcp__t3-code__t3_environment_*,mcp__t3-code__t3_worktree_*,mcp__t3-code__t3_attachment_*,mcp__t3-code__t3_workflow_stop,mcp__t3-code__t3_background_wait,mcp__t3-code__t3_pending_request,mcp__t3-code__t3_queue,mcp__t3-code__device_*,mcp__t3-code__*schedule*,mcp__t3-code__orchestrator_capabilities,mcp__t3-code__delegate_task,mcp__t3-code__task_*,mcp__t3-code__request_secret,mcp__t3-code__create_threads,mcp__t3-code__preview_recording_*,mcp__t3-code__preview_set_appearance,mcp__t3-code__*pull_request_guide*

{ config, ... }:
let
  hm = config.flake.modules.homeManager;
in
{
  flake.modules.homeManager.t3code = {
    key = "flake.modules.homeManager.t3code:base";
    imports = [
      hm.t3code-desktop
      (
        { lib, config, pkgs, ... }:
        let
          cfg = config.services.t3code;

          execArgs =
            [
              "${pkgs.unstable.t3code}/bin/t3"
              "serve"
              "--host"
              cfg.host
              "--port"
              (toString cfg.port)
            ]
            ++ lib.optionals cfg.tailscaleServe (
              [ "--tailscale-serve" ]
              ++ lib.optionals (cfg.tailscaleServePort != null && cfg.tailscaleServePort != 443) [
                "--tailscale-serve-port"
                (toString cfg.tailscaleServePort)
              ]
            );

          servicePath = lib.concatStringsSep ":" (
            [
              "/run/wrappers/bin"
              "${config.home.homeDirectory}/.local/bin"
              "${config.home.homeDirectory}/.nix-profile/bin"
              "${config.home.homeDirectory}/.local/state/nix/profile/bin"
              "${config.home.profileDirectory}/bin"
              "/nix/var/nix/profiles/default/bin"
              "/run/current-system/sw/bin"
              (lib.makeBinPath [
                pkgs.nodejs
                pkgs.python3
                pkgs.git
                pkgs.bash
                pkgs.coreutils
                pkgs.gnutar
                pkgs.gzip
                pkgs.tailscale
              ])
            ]
            ++ cfg.extraPath
          );
        in
        {
          options.services.t3code = {
            host = lib.mkOption {
              type = lib.types.str;
              default = "127.0.0.1";
              description = "Host/interface for headless `t3 serve` to bind.";
            };

            port = lib.mkOption {
              type = lib.types.port;
              default = 3773;
              description = "HTTP/WebSocket port for headless `t3 serve`.";
            };

            tailscaleServe = lib.mkOption {
              type = lib.types.bool;
              default = true;
              description = "Whether to expose `t3 serve` over Tailscale Serve HTTPS.";
            };

            tailscaleServePort = lib.mkOption {
              type = lib.types.nullOr lib.types.port;
              default = 443;
              description = ''
                HTTPS port for Tailscale Serve when `tailscaleServe` is enabled.
                `443` or `null` omits `--tailscale-serve-port` to use the default HTTPS port 443.
              '';
            };

            extraPath = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
              description = "Additional PATH entries appended to the `t3code` systemd user service.";
            };
          };

          config = {
            systemd.user.services.t3code = {
              Unit.Description = "T3 Code headless server";
              Service = {
                ExecStart = lib.concatStringsSep " " execArgs;
                Restart = "on-failure";
                RestartSec = "5s";
                Environment = [
                  "DO_NOT_TRACK=1"
                  "T3CODE_OTEL_SDK_DISABLED=true"
                  "PATH=${servicePath}"
                ];
              };
              Install.WantedBy = [ "default.target" ];
            };
          };
        }
      )
    ];
  };

  flake.modules.nixos.t3code = {
    key = "flake.modules.nixos.t3code:base";
    imports = [
      (
        { config, lib, pkgs, ... }:
        let
          cfg = config.services.t3code;
        in
        {
          options.services.t3code = {
            host = lib.mkOption {
              type = lib.types.str;
              default = "127.0.0.1";
              description = "Host/interface for headless `t3 serve` to bind.";
            };

            port = lib.mkOption {
              type = lib.types.port;
              default = 3773;
              description = "HTTP/WebSocket port for headless `t3 serve`.";
            };

            tailscaleServe = lib.mkOption {
              type = lib.types.bool;
              default = true;
              description = "Whether to expose `t3 serve` over Tailscale Serve HTTPS.";
            };

            tailscaleServePort = lib.mkOption {
              type = lib.types.nullOr lib.types.port;
              default = 443;
              description = ''
                HTTPS port for Tailscale Serve when `tailscaleServe` is enabled.
                `443` or `null` omits `--tailscale-serve-port` to use the default HTTPS port 443.
              '';
            };

            desktopClientMode = lib.mkOption {
              type = lib.types.bool;
              default = false;
              description = ''
                Configure `t3code-desktop` as a thin client (`localEnvironmentEnabled = false`
                in `~/.t3/userdata/desktop-settings.json`) so it connects to the headless
                `t3 serve` daemon instead of spawning a competing local backend.
              '';
            };

            extraPath = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
              description = "Additional PATH entries appended to the `t3code` systemd user service.";
            };
          };

          config = {
            # start user manager at boot, no login needed
            users.users.yeshey.linger = true;

            home-manager.users.yeshey = {
              imports = [ hm.t3code ];
              services.t3code = {
                inherit (cfg)
                  host
                  port
                  tailscaleServe
                  tailscaleServePort
                  extraPath
                  ;
              };
              programs.t3code-desktop.localEnvironmentEnabled = lib.mkIf cfg.desktopClientMode false;
            };

            # Optional but recommended so headless browser screenshots have clean fonts
            fonts.packages = with pkgs; [
              noto-fonts
              liberation_ttf
            ];
          };
        }
      )
    ];
  };
}
