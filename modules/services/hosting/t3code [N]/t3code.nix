# to exclude the worst and biggest tools
# --exclude-tools mcp__t3-code__t3_thread_*,mcp__t3-code__t3_project_*,mcp__t3-code__t3_environment_*,mcp__t3-code__t3_worktree_*,mcp__t3-code__t3_attachment_*,mcp__t3-code__t3_workflow_stop,mcp__t3-code__t3_background_wait,mcp__t3-code__t3_pending_request,mcp__t3-code__t3_queue,mcp__t3-code__device_*,mcp__t3-code__*schedule*,mcp__t3-code__orchestrator_capabilities,mcp__t3-code__delegate_task,mcp__t3-code__task_*,mcp__t3-code__request_secret,mcp__t3-code__create_threads,mcp__t3-code__preview_recording_*,mcp__t3-code__preview_set_appearance,mcp__t3-code__*pull_request_guide*

{ config, ... }:
let
  hm = config.flake.modules.homeManager;
in
{
  flake.modules.homeManager.t3code =
    { lib, config, pkgs, ... }:
    {
      home.packages = [ pkgs.unstable.t3code ];

      systemd.user.services.t3code = {
        Unit.Description = "T3 Code headless server";
        Service = {
          ExecStart = "${pkgs.unstable.t3code}/bin/t3 serve --host 127.0.0.1 --port 3773 --tailscale-serve --tailscale-serve-port 8445";
          Restart = "on-failure";
          RestartSec = "5s";
          Environment = [
            "DO_NOT_TRACK=1"
            "T3CODE_OTEL_SDK_DISABLED=true"
            "PATH=${
              lib.makeBinPath [
                pkgs.nodejs
                pkgs.python3
                pkgs.git
                pkgs.bash
                pkgs.coreutils
                pkgs.gnutar
                pkgs.gzip
                pkgs.tailscale
              ]
            }:${config.home.profileDirectory}/bin"
          ];
        };
        Install.WantedBy = [ "default.target" ];
      };
    };

  flake.modules.nixos.t3code =
    { pkgs, ... }:
    {
      # start user manager at boot, no login needed
      users.users.yeshey.linger = true;
      home-manager.users.yeshey.imports = [ hm.t3code ];

      # Optional but recommended so headless browser screenshots have clean fonts
      fonts.packages = with pkgs; [
        noto-fonts
        liberation_ttf
      ];
    };
}
