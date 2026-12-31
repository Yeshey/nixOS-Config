# For background processes to not be killed you might need to take a look here: https://github.com/agnostic-apollo/Android-Docs/blob/master/en/docs/apps/processes/phantom-cached-and-empty-processes.md#internal-details-for-android-14-and-higher
# Run `termux-wake-lock` as well, you might have to give it extra premissions.
# try on the PC before you do on the phone: nix build --impure .#nixOnDroidConfigurations.nix-on-droid.activationPackage
# connect the screen to computer: `scrcpy --render-driver=opengl`
# If something is taking too long to build, check if it was built by Hydra: `nix run nixpkgs#hydra-check -- --arch aarch64-linux blender`
# If Android says "insufficient storage" despite GBs of free space,
# the F2FS GC is overwhelmed. Fix as root: 
#   echo 1 > /sys/fs/f2fs/dm-33/gc_urgent && echo 50 > /sys/fs/f2fs/dm-33/gc_urgent_sleep_time
# Then run: fstrim -v /data && nix-collect-garbage -d && watch -n 5 'cat /sys/fs/f2fs/dm-33/free_segments; cat /sys/fs/f2fs/dm-33/dirty_segments'
{ inputs, lib, ... }:
{
  flake.modules.nixOnDroid.nix-on-droid =
    { pkgs, ... }:
    {
      imports = with inputs.self.modules.nixOnDroid; [
        sshd-droid
        proot-fix
        browser-egress-proxy
        # root-droid
      ];

      nix.extraOptions = ''
        experimental-features = nix-command flakes pipe-operators
      '';
      nix.nixPath = [ "nixpkgs=flake:nixpkgs" ];
      nix.registry.nixpkgs.flake = inputs.nixpkgs;

      nix.substituters = [
        "https://install.determinate.systems"
        "https://nix-community.cachix.org"
      ];
      nix.trustedPublicKeys = [
        "cache.flakehub.com-3:hJuILl5sVK4iKm86JzgdXW12Y2Hwd5G07qKtHTOcDCM"
        "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
      ];

      android-integration.am.enable = true;
      android-integration.termux-open-url.enable = true;
      android-integration.xdg-open.enable = true;
      android-integration.termux-wake-lock.enable = true;
      android-integration.termux-wake-unlock.enable = true;

      environment.packages = with pkgs; [
        wget curl tree git
        htop nix-output-monitor
        procps diffutils findutils util-linux
        zip unzip gnutar gzip xz
        gnugrep gnused nano
        devenv ookla-speedtest unixtools.ping
      ];

      # font that supports starship theme
      terminal.font = "${pkgs.nerd-fonts.jetbrains-mono}/share/fonts/truetype/NerdFonts/JetBrainsMono/JetBrainsMonoNerdFont-Regular.ttf";

      home-manager.config =
        { ... }:
        {
          imports = with inputs.self.modules.homeManager; [
            standalone-hm
            # system-cli

            zed-editor-host
            nvix
            tmux
            shell
            ssh
            starship
            direnv
            nh
            nix-index-database
            nix-your-shell
            gc
          ];

          programs.git = {
            enable = true;
            settings.user.name  = "Yeshey";
            settings.user.email = "yesheysangpo@hotmail.com";
            signing.format = null;
          };
          programs.zsh = {
            enable = true;
            history.path = lib.mkForce "/data/data/com.termux.nix/files/home/storage/Documents/Syncthing/zshHistory/.zsh_history";
            shellAliases = {
              update-remote = lib.mkForce "nix-on-droid switch --flake github:Yeshey/nixOS-Config#nix-on-droid --max-jobs 2 --cores 2 --option 'experimental-features' 'nix-command flakes pipe-operators' -v |& ${pkgs.nix-output-monitor}/bin/nom";
              update = lib.mkForce "echo 'updating from local .setup...' && nix-on-droid switch --flake $HOME/.setup#nix-on-droid --max-jobs 2 --cores 2 --option 'experimental-features' 'nix-command flakes pipe-operators' -v |& ${pkgs.nix-output-monitor}/bin/nom";
              clean = lib.mkForce "${pkgs.writeShellScript "nix-clean" ''
                nix-collect-garbage -d
                nix-store --gc
                for d in /nix/var/nix/builds/*/; do
                  echo "Deleting: $d"
                  chmod -R u+rwx "$d" && rm -rf "$d"
                done
                echo 'Displaying stray roots:'
                nix-store --gc --print-roots | egrep -v '^(/nix/var|/run/current-system|/run/booted-system|/proc|\\{memory|\\{censored)'
              ''}";
            };
            initContent = lib.mkBefore ''
              echo "Welcome to your shell!"
              termux-wake-lock
            '';
          };
          home.activation.storageSymlink = ''
            ln -sfn /storage/emulated/0 $HOME/storage
          '';
          home.enableNixpkgsReleaseCheck = false;
          home.stateVersion = "24.05";
        };

      user.shell = "${pkgs.zsh}/bin/zsh";
      system.stateVersion = "24.05";
    };
}
