let
  mkCleanSyncthing = pkgs: pkgs.writeShellScriptBin "cleansyncthing" ''
    echo "Deleting Syncthing conflict files in: $(pwd)"
    find . -mount -mindepth 1 -type f \
        -not \( -path "*/.Trash-1000/*" -or -path "*.local/share/Trash/*" \) \
        -name "*.sync-conflict-*" -ls -delete
  '';

  mkCleanGit = pkgs: pkgs.writeShellScriptBin "cleangit" ''
    dry_run=""
    if [ "$1" = "--dry-run" ]; then
      dry_run="n"
    fi

    find . -type d -name '.git' | sort | while IFS= read -r gitdir; do
      repo="$(dirname "$gitdir")"
      echo "Cleaning $repo"
      (cd "$repo" && git clean -fdX$dry_run)
    done
  '';

  combfiles = pkgs: pkgs.writeShellScriptBin "combfiles" (builtins.readFile ./combfiles.sh);

  portableScripts = pkgs: [ (mkCleanSyncthing pkgs) (mkCleanGit pkgs) (combfiles pkgs) ];
in
{
  flake.modules.nixos.my-scripts =
    { pkgs, lib, config, ... }:
    let
      cfg = config.my-scripts;

      # Extract variables for readability in the scripts
      flakeLoc = cfg.flakeLocation;
      hostName = cfg.hostName;

      upgrade = pkgs.writeShellScriptBin "upgrade" ''
        # Trap to rollback flake.lock if the update is interrupted
        trap "cd '${flakeLoc}' && git checkout -- flake.lock" INT

        if [[ $EUID -ne 0 ]]; then
          echo "This script must be run with sudo. Please run it again as: sudo $0"
          exit 1
        fi

        echo "Updating flake at ${flakeLoc}..."
        nix flake update --flake "${flakeLoc}"

        if nixos-rebuild switch --flake "${flakeLoc}#${hostName}"; then
            echo "NixOS upgrade successful."
        else
            echo "Upgrade failed, attempting to update ONLY nixpkgs..."
            cd "${flakeLoc}" && git checkout -- flake.lock
            if nixos-rebuild switch --flake "${flakeLoc}#${hostName}" --update-input nixpkgs; then
                echo "NixOS upgrade with nixpkgs update successful."
            else
                echo "NixOS upgrade failed. Rolling back changes to flake.lock"
                cd "${flakeLoc}" && git checkout -- flake.lock
                exit 1
            fi
        fi
      '';

      update-with-remote-off = pkgs.writeShellScriptBin "update-with-remote-off" ''
        export GIT_SSH_COMMAND="ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null"

        if [[ $EUID -ne 0 ]]; then
          echo "This script must be run with sudo."
          exit 1
        fi

        if [ -z "$1" ]; then
            echo "Usage: sudo update-with-remote-off user@ip"
            exit 1
        fi

        REMOTE_ADDR=$1
        if [[ "$REMOTE_ADDR" == *"@"* ]]; then
            REMOTE_USER=''${REMOTE_ADDR%%@*}
            REMOTE_IP=''${REMOTE_ADDR##*@}
        else
            REMOTE_USER="root"
            REMOTE_IP="$REMOTE_ADDR"
        fi

        if nixos-rebuild boot --flake "${flakeLoc}#${hostName}" \
            --build-host "$REMOTE_USER@$REMOTE_IP" \
            --verbose \
            --option eval-cache false; then
            
            echo "NixOS update successful. Shutting down..."
            ssh -o StrictHostKeyChecking=no "$REMOTE_USER@$REMOTE_IP" "sudo poweroff"
            poweroff
        else
            echo "Update failed. Shutdown aborted."
            exit 1
        fi
      '';

      update-with-remote = pkgs.writeShellScriptBin "update-with-remote" ''
        export GIT_SSH_COMMAND="ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null"

        if [[ $EUID -ne 0 ]]; then
          echo "This script must be run with sudo."
          exit 1
        fi

        if [ -z "$1" ]; then
            echo "Usage: sudo update-with-remote user@ip"
            exit 1
        fi

        REMOTE_ADDR=$1
        if [[ "$REMOTE_ADDR" == *"@"* ]]; then
            REMOTE_USER=''${REMOTE_ADDR%%@*}
            REMOTE_IP=''${REMOTE_ADDR##*@}
        else
            REMOTE_USER="root"
            REMOTE_IP="$REMOTE_ADDR"
        fi

        nixos-rebuild boot --flake "${flakeLoc}#${hostName}" \
            --build-host "$REMOTE_USER@$REMOTE_IP" \
            --verbose \
            --option eval-cache false
      '';

      clean = pkgs.writeShellScriptBin "clean" ''
        set -euo pipefail

        OPTIMISE=0
        FULL_BALANCE=0
        for arg in "$@"; do
          case "$arg" in
            --optimise|--optimize) OPTIMISE=1 ;;
            --full-balance) FULL_BALANCE=1 ;;
            -h|--help)
              cat <<'EOF'
Usage: clean [OPTIONS]

Cleans old Nix generations, Docker/Podman/Flatpak data, systemd journals,
coredumps, safe user caches, and runs a quick Btrfs balance if root is Btrfs.

Options:
  --optimise       Also run nix-store --optimise (slow: hashes entire /nix/store)
  --full-balance   Run an unbounded Btrfs balance (-dusage=50 -musage=50) instead of bounded
  -h, --help       Show this help message
EOF
              exit 0
              ;;
            *)
              echo "Unknown option: $arg (use --help)" >&2
              exit 1
              ;;
          esac
        done

        SUDO_KEEPALIVE_PID=""
        cleanup_sudo() {
          if [ -n "$SUDO_KEEPALIVE_PID" ]; then
            kill "$SUDO_KEEPALIVE_PID" 2>/dev/null || true
          fi
        }
        trap cleanup_sudo EXIT

        # Authenticate once up front and keep the sudo ticket alive so long GC /
        # Btrfs balance passes don't stall waiting for a second password prompt.
        if [ "$EUID" -ne 0 ]; then
          sudo -v
          (
            trap 'kill "''${SLEEP_PID:-}" 2>/dev/null || true; exit 0' TERM INT
            while kill -0 "$$" 2>/dev/null; do
              sleep 60 &
              SLEEP_PID=$!
              wait "$SLEEP_PID" 2>/dev/null || true
              sudo -n -v 2>/dev/null || exit 0
            done
          ) </dev/null >/dev/null 2>&1 &
          SUDO_KEEPALIVE_PID=$!
        fi

        echo "=== Disk usage before ==="
        df -h /
        if [ "$(stat -f -c %T / 2>/dev/null || true)" = "btrfs" ] && command -v btrfs >/dev/null 2>&1; then
          sudo btrfs filesystem usage / | grep -E "Device allocated|Device unallocated|Used:|Free \(estimated\)|Data,|Metadata," || true
        fi

        echo ""
        echo "=== [1/7] Nix garbage collection ==="
        if command -v nh >/dev/null 2>&1; then
          # Clean current user's old generations & gcroots without running GC yet
          if [ "$EUID" -ne 0 ]; then
            nh clean user --no-gc || true
          fi
          # Use --no-gc because `nh clean all` invokes `nix store gc` without -v,
          # whose TTY progress-bar logger hides all deletion output until GC ends.
          sudo nh clean all --no-gc
          echo "Running Nix store garbage collection..."
          sudo nix-store --gc
        else
          if [ "$EUID" -ne 0 ]; then
            nix-env --delete-generations old 2>/dev/null || true
          fi
          sudo nix-collect-garbage -d
        fi
        if [ "$OPTIMISE" -eq 1 ]; then
          echo "Running nix-store --optimise (scans entire /nix/store; may take several minutes)..."
          sudo nix-store --optimise -v
        else
          echo "Note: skipped slow nix-store --optimise (pass --optimise to run full store deduplication)."
        fi

        echo ""
        echo "=== [2/7] Checking stray GC roots & orphaned container profiles ==="
        sudo nix-store --gc --print-roots \
          | grep -Ev "^(/nix/var|/run/current-system|/run/booted-system|/proc|\{memory|\{censored)" \
          || echo "None."
        if [ -d /nix/var/nix/profiles/per-container ]; then
          for cdir in /nix/var/nix/profiles/per-container/*; do
            [ -e "$cdir" ] || continue
            cname="$(basename "$cdir")"
            if ! systemctl list-unit-files "container@''${cname}.service" 2>/dev/null | grep -q "container@''${cname}.service"; then
              echo "WARNING: Orphaned container profile found: $cdir (no container@''${cname}.service unit)."
              echo "         If no longer needed, remove it and its /nix/var/nix/gcroots/auto symlink, then re-run clean."
            fi
          done
        fi

        echo ""
        echo "=== [3/7] Docker, Podman & Flatpak ==="
        if command -v docker >/dev/null 2>&1 && systemctl is-active --quiet docker.service 2>/dev/null; then
          sudo docker system prune -a --volumes --force
        fi
        if command -v podman >/dev/null 2>&1; then
          sudo podman system prune -a -f || true
        fi
        if command -v flatpak >/dev/null 2>&1; then
          sudo flatpak uninstall --unused -y || true
        fi

        echo ""
        echo "=== [4/7] Systemd journal & coredumps ==="
        sudo journalctl --vacuum-size=200M || true
        if [ -d /var/lib/systemd/coredump ]; then
          sudo rm -rf /var/lib/systemd/coredump/*
        fi

        echo ""
        echo "=== [5/7] Safe user caches ==="
        if [ -n "''${HOME:-}" ] && [ "$HOME" != "/root" ]; then
          rm -rf \
            "$HOME/.npm/_cacache" \
            "$HOME/.npm/_npx" \
            "$HOME/.npm/_logs" \
            "$HOME/.cache/pip" \
            "$HOME/.cache/mesa_shader_cache" \
            "$HOME/.cache/nix/eval-cache-v"* \
            "$HOME/.cache/nix/tarball-cache-v"* 2>/dev/null || true
        fi

        echo ""
        echo "=== [6/7] Btrfs balance ==="
        if [ "$(stat -f -c %T / 2>/dev/null || true)" = "btrfs" ] && command -v btrfs >/dev/null 2>&1; then
          sudo btrfs balance start -dusage=0 / || true
          if [ "$FULL_BALANCE" -eq 1 ]; then
            echo "Running full Btrfs balance (-dusage=50, -musage=50)..."
            sudo btrfs balance start -dusage=50 / || true
            sudo btrfs balance start -musage=50 / || true
          else
            echo "Running bounded Btrfs balance (-dusage=50 -dlimit=15, -musage=50 -mlimit=5)..."
            sudo btrfs balance start -dusage=50 -dlimit=15 / || true
            sudo btrfs balance start -musage=50 -mlimit=5 / || true
          fi
        else
          echo "Root filesystem is not Btrfs; skipping."
        fi

        echo ""
        echo "=== [7/7] Disk usage after ==="
        df -h /
        if [ "$(stat -f -c %T / 2>/dev/null || true)" = "btrfs" ] && command -v btrfs >/dev/null 2>&1; then
          sudo btrfs filesystem usage / | grep -E "Device allocated|Device unallocated|Used:|Free \(estimated\)|Data,|Metadata," || true
        fi

        if [ -e /run/booted-system ] && [ -e /run/current-system ] && \
           [ "$(readlink -f /run/booted-system)" != "$(readlink -f /run/current-system)" ]; then
          echo ""
          echo "Note: /run/booted-system differs from /run/current-system."
          echo "      Reboot and run 'clean' again to free the old booted system generation."
        fi
        echo "Cleanup complete."
      '';
    in
    {
      options.my-scripts = {
        enable = lib.mkEnableOption "host-level custom scripts";
        
        flakeLocation = lib.mkOption {
          type = lib.types.str;
          default = "/home/yeshey/.setup";
          description = "Path to the NixOS configuration flake.";
        };

        hostName = lib.mkOption {
          type = lib.types.str;
          default = config.networking.hostName;
          description = "The hostname to use when rebuilding the flake.";
        };
      };

      config = lib.mkIf cfg.enable {
        environment.systemPackages =
          (portableScripts pkgs)
          ++ [ upgrade update-with-remote-off update-with-remote clean ];
      };
    };

  flake.modules.homeManager.my-scripts =
    { pkgs, ... }:
    {
      home.packages = portableScripts pkgs;
    };
}