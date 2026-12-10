{
  inputs,
  ...
}:
{
  flake.modules.nixos.skyloft = 
  { pkgs, lib, ... }:
  {
    imports = with inputs.self.modules.nixos; [
      system-cli
      plasma-minimal
      systemd-boot
      btrfs
      impermanence

      yeshey-syncthing

      # box64-binfmt

      # hosting
      # speedtest-tracker
      vnstat
      searx
      code-server
      xrdp
      vscodium
      firefox
      # open-vpn
      luanti-server
      # jupyter
      open-webui
      t3code
      omniroute
      # openhands
      llama-cpp-qwen-3-6-iq2 # Prefill 10.65 tok/s Decode 6.76 tok/s
      # llama-cpp-qwen-3-6-q2 # (change to this one for coding) Prefill 12.58 tok/s Decode 4.76 tok/s
      tailscale-skyloft
      forgejo
      olivetin
      owntracks
      managed-containers
      # arcane
      kubo
      minecraft
    ];
    home-manager.sharedModules = [
      inputs.self.modules.homeManager.skyloft
    ];
    nixpkgs.config.allowUnsupportedSystem = true;
    nixpkgs.config.allowBroken = true;

    environment.systemPackages = with pkgs; [
      github-desktop
    ];

    services.t3code.tailscaleServePort = 8445;

    restic-rclone-backups.jobs.servers = {
      enable           = true;
      user             = "root";
      paths            = [
        "/var/lib/luanti-anarchyMineclonia/world"
        "/srv/minecraft"
        "/opt/docker/overleaf/overleaf-data"
        # OmniRoute: only the consistent SQLite snapshots written by its own
        # backup routine (daily auto-backup); copying the live storage.sqlite
        # would race the WAL.
        "/var/lib/omniroute/data/db_backups"
        # OwnTracks: plain .rec location logs, JSON metadata, and the compacted
        # LMDB snapshot written to ghash-backup/ by preStart (live ghash/ is excluded).
        "/var/lib/owntracks"
      ];
      rcloneRemoteName = "OneDriveISCTE";
      rcloneRemotePath = "Backups/ResticBackups/servers";
      rcloneConfigFile = "/root/.config/rclone/rclone.conf";
      passwordFile     = builtins.toFile "restic-password" "123456789";
      initialize       = false;
      startAt          = "*-*-* 14:00:00";
      randomizedDelaySec = "6h";
      prune.keep = { within = "1d"; daily = 2; weekly = 2; monthly = 6; yearly = 3; };
      exclude = [
        "**/.var"
        "**/RecordedClasses"
        "**/Games"
        "**/*.sqlite-wal"
        "**/*.sqlite-shm"
        "/var/lib/owntracks/ghash"
        "/var/lib/owntracks/ghash-backup.tmp"
      ];
    };

    # Create a consistent, compacted hot snapshot of OwnTracks' LMDB database
    # before restic reads /var/lib/owntracks (avoiding copying live data.mdb/lock.mdb).
    systemd.services.restic-backups-servers.preStart = lib.mkAfter ''
      if [ -f /var/lib/owntracks/ghash/data.mdb ]; then
        rm -rf /var/lib/owntracks/ghash-backup.tmp
        install -d -m 0750 -o owntracks -g owntracks /var/lib/owntracks/ghash-backup.tmp
        ${pkgs.util-linux}/bin/runuser -u owntracks -- \
          ${pkgs.lmdb.bin}/bin/mdb_copy -c /var/lib/owntracks/ghash /var/lib/owntracks/ghash-backup.tmp
        rm -rf /var/lib/owntracks/ghash-backup
        mv /var/lib/owntracks/ghash-backup.tmp /var/lib/owntracks/ghash-backup
      fi
    '';

    my-scripts = {
      enable = true;
      flakeLocation = "/home/yeshey/.setup";
    };

    services.openssh = {
      settings.PasswordAuthentication = false;
      settings.KbdInteractiveAuthentication = false;
      settings.PermitRootLogin = "prohibit-password";
      settings.PerSourcePenalties = "no"; # sometimes killed reverse proxy tunnels
    };

    networking.hostName = "skyloft"; 
  };
  flake.modules.homeManager.skyloft = { };
}
