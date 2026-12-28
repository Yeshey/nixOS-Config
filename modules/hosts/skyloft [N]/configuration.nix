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
      # ollama
      t3code
      omniroute
      # openhands
      llama-cpp-qwen-4-unbound-iq2 # nokeepai Unbound v2.0 IQ2_M (160K q8_0 KV, lazy PLE): bench pp256 12.29 / tg128 5.90 tok/s; live decode 5.79 tok/s
      # llama-cpp-qwen-3-6-iq2 # Prefill 10.65 tok/s Decode 6.76 tok/s (bench pp256 15.59 / tg128 5.77; live decode 4.65 tok/s)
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

    services.t3code = {
      tailscaleServePort = 8445;
      extraPath = [ "${pkgs.uv}/bin" ];
    };

    # Unload idle llama-swap models after 1h 15min (4500s) instead of the 15min base default.
    services.llama-swap.settings.globalTTL = 4500;

    # Cap per-user swap at half of the 16 GiB swapfile so a runaway SSH/agent process cannot
    # exhaust server swap and starve llama-swap, minecraft, or docker.
    systemd.slices."user-" = {
      overrideStrategy = "asDropin";
      sliceConfig.MemorySwapMax = "8G";
    };

    # Secrets consumed by T3 Code workflows & HillClimbBolsa judge (runs as yeshey)
    sops.secrets = {
      "t3coder_bot" = {
        owner = "yeshey";
        mode = "0400";
      };
      "alpaca_paper_key" = {
        owner = "yeshey";
        mode = "0400";
      };
      "alpaca_paper_secret" = {
        owner = "yeshey";
        mode = "0400";
      };
    };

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
        # Hermes Agent: memories, skills, profiles, cron, and consistent SQLite hot
        # snapshots written to /var/lib/hermes-db-backups by preStart (live *.db/*.sqlite
        # + WAL/SHM, caches, logs, and browser profiles are excluded).
        "/var/lib/hermes"
        "/var/lib/hermes-db-backups"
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
        "/var/lib/hermes/**/*.db"
        "/var/lib/hermes/**/*.db-wal"
        "/var/lib/hermes/**/*.db-shm"
        "/var/lib/hermes/**/*.sqlite"
        "/var/lib/hermes/**/*.sqlite3"
        "/var/lib/hermes/**/*.sqlite3-wal"
        "/var/lib/hermes/**/*.sqlite3-shm"
        "/var/lib/hermes/.hermes/cache"
        "/var/lib/hermes/.hermes/logs"
        "/var/lib/hermes/.hermes/profiles/*/logs"
        "/var/lib/hermes/.hermes/browser-profile"
        "/var/lib/hermes/.hermes/bot-desktop/browser-profile"
        "/var/lib/hermes/.hermes/profiles/*/bot-desktop/browser-profile"
        "/var/lib/hermes/.hermes/profiles/*/bot-desktop/xdg/.cache"
        "/var/lib/hermes/.hermes/profiles/*/bot-desktop/launcher.log"
        "/var/lib/hermes/.hermes/profiles/*/bot-desktop/rfb.sock"
        "/var/lib/hermes/.hermes/bot-desktop/xdg/.cache"
        "/var/lib/hermes/.hermes/bot-desktop/launcher.log"
        "/var/lib/hermes/.hermes/bot-desktop/rfb.sock"
        "/var/lib/hermes-db-backups.tmp"
      ];
    };

    # Create consistent, compacted hot snapshots of live databases before restic runs:
    # - OwnTracks LMDB (ghash -> ghash-backup/)
    # - Hermes SQLite WAL databases under /var/lib/hermes -> /var/lib/hermes-db-backups/
    systemd.services.restic-backups-servers.preStart = lib.mkAfter ''
      if [ -f /var/lib/owntracks/ghash/data.mdb ]; then
        rm -rf /var/lib/owntracks/ghash-backup.tmp
        install -d -m 0750 -o owntracks -g owntracks /var/lib/owntracks/ghash-backup.tmp
        ${pkgs.util-linux}/bin/runuser -u owntracks -- \
          ${pkgs.lmdb.bin}/bin/mdb_copy -c /var/lib/owntracks/ghash /var/lib/owntracks/ghash-backup.tmp
        rm -rf /var/lib/owntracks/ghash-backup
        mv /var/lib/owntracks/ghash-backup.tmp /var/lib/owntracks/ghash-backup
      fi

      hermes_state="/var/lib/hermes"
      hermes_db_backup="/var/lib/hermes-db-backups"
      hermes_db_tmp="/var/lib/hermes-db-backups.tmp"
      if [ -d "$hermes_state" ]; then
        rm -rf "$hermes_db_tmp"
        install -d -m 0750 -o hermes -g hermes "$hermes_db_tmp"
        while IFS= read -r -d "" db; do
          [ -s "$db" ] || continue
          head -c 16 "$db" | grep -q '^SQLite format 3' || continue
          rel="''${db#"$hermes_state"/}"
          dst="$hermes_db_tmp/$rel"
          dst_sql="$(printf '%s' "$dst" | sed "s/'/'''/g")"
          install -d -m 0750 -o hermes -g hermes "$(dirname "$dst")"
          ${pkgs.util-linux}/bin/runuser -u hermes -- \
            ${pkgs.sqlite}/bin/sqlite3 "$db" "PRAGMA busy_timeout = 10000; VACUUM INTO '$dst_sql';"
        done < <(find "$hermes_state" -type f \( -name '*.db' -o -name '*.sqlite' -o -name '*.sqlite3' \) -print0)
        rm -rf "$hermes_db_backup"
        mv "$hermes_db_tmp" "$hermes_db_backup"
      else
        install -d -m 0750 -o hermes -g hermes "$hermes_db_backup"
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
  flake.modules.homeManager.skyloft = {
    programs.languagetool-ngram.enable = false;
  };
}
