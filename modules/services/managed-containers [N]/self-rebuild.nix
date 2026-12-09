{ inputs, ... }:
{
  flake.modules.nixos.managed-containers =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      hostName = config.networking.hostName;
      flakeSource = toString inputs.self.outPath;

      selfRebuildContainers = lib.filterAttrs (
        _: c: c.enable && c.selfRebuild.enable
      ) config.managedContainers;

      defaultLocalNix = ''
        # Local NixOS overrides for this container.
        # Edit this file, then run:
        #   container-rebuild check   # validate without switching
        #   container-rebuild apply   # build and live-switch
        #
        # Shared pkgs namespaces available: pkgs.*, pkgs.unstable.*, pkgs.unstable-small.*, pkgs.nur.*
        # Host-locked settings (cannot be overridden): networking/DNS/IPv6/anonymization/nixpkgs.pkgs
        { pkgs, lib, ... }:
        {
          # environment.systemPackages = with pkgs; [
          #   ripgrep
          #   pkgs.unstable.jq
          # ];
        }
      '';

      defaultLocalNixFile = pkgs.writeText "managed-container-default-local.nix" defaultLocalNix;

      mkReadme =
        name: cfg:
        pkgs.writeText "managed-container-readme-${name}.md" ''
          # Container Self-Configuration (`${name}`)

          This container is a NixOS system managed by the host (`${hostName}`) with a shared `/nix/store` and shared `pkgs` overlays.

          ## How to modify this container

          1. Edit `/etc/nixos/local.nix` (regular NixOS module: `{ pkgs, lib, ... }: { ... }`).
          2. Validate: `container-rebuild check`
          3. Apply live: `container-rebuild apply`

          ## Commands

          - `container-rebuild check` — evaluate and build `/etc/nixos/local.nix` without switching.
          - `container-rebuild apply` — build and live-switch the container to `/etc/nixos/local.nix`.
          - `container-rebuild rollback` — restore the last known-good `/etc/nixos/local.nix` and apply.
          - `container-rebuild diff` — diff `/etc/nixos/local.nix` against the last applied version.
          - `container-rebuild status` — show last rebuild status and active system path.
          - `container-rebuild log [N]` — show last N lines (default 80) of the rebuild log.
          - `container-net-check` — verify network routing, DNS, Tor status, and isolation.

          ## Available package sets

          - `pkgs.<name>` — host stable nixpkgs
          - `pkgs.unstable.<name>` — host nixpkgs-unstable (shared store, zero extra disk duplication)
          - `pkgs.unstable-small.<name>` — host nixpkgs-unstable-small
          - `pkgs.nur.<name>` — NUR packages

          ## Environment & Host-Locked Invariants

          - Network: guest `${cfg._internal.localAddress}`, host gateway `${cfg._internal.hostAddress}`, anonymized: `${lib.boolToString cfg.anonymize}`.
          - Host service ports on `${cfg._internal.hostAddress}`: ${
            if cfg.hostServicePorts == [ ] then
              "none"
            else
              lib.concatStringsSep ", " (map (p: toString p.hostPort) cfg.hostServicePorts)
          }.
          - Exposed guest ports: ${
            if cfg.exposePorts == [ ] then
              "none"
            else
              lib.concatStringsSep ", " (map (p: "${toString p.guestPort}->host:${toString p.hostPort}") cfg.exposePorts)
          }.
          - Host-enforced settings (`nixpkgs.pkgs`, DNS, IPv6, routes${lib.optionalString cfg.anonymize ", UTC timezone"}) are locked at priority 40 and cannot be overridden.
        '';

      # Guest CLI installed inside every self-rebuild-enabled container.
      guestCli = pkgs.writeShellApplication {
        name = "container-rebuild";
        runtimeInputs = with pkgs; [
          coreutils
          diffutils
          gnugrep
        ];
        text = ''
          set -euo pipefail

          STATE_DIR="/run/container-rebuild"
          LOCAL_NIX="/etc/nixos/local.nix"
          REQ_FILE="$STATE_DIR/request"
          STATUS_FILE="$STATE_DIR/status"
          LOG_FILE="$STATE_DIR/log"
          LAST_GOOD="$STATE_DIR/last-good.nix"

          usage() {
            cat <<'EOF'
          Usage: container-rebuild <check|apply|rollback|diff|status|log [N]>
          EOF
          }

          cmd="''${1:-}"
          case "$cmd" in
            check|apply|rollback)
              if [ "$cmd" != "rollback" ]; then
                if [ ! -f "$LOCAL_NIX" ] || [ -L "$LOCAL_NIX" ]; then
                  echo "error: $LOCAL_NIX must exist as a regular file" >&2
                  exit 1
                fi
              fi

              nonce="$(date +%s)-$$-$RANDOM"
              tmp="$STATE_DIR/.request.$nonce"
              printf 'nonce=%s\naction=%s\n' "$nonce" "$cmd" > "$tmp"
              chmod 0664 "$tmp" 2>/dev/null || true
              mv -f "$tmp" "$REQ_FILE"

              echo "Requested host rebuild ($cmd, id=$nonce)..."
              waited=0
              while [ "$waited" -lt 1800 ]; do
                if [ -r "$STATUS_FILE" ]; then
                  s_nonce="$(grep -m1 '^nonce=' "$STATUS_FILE" 2>/dev/null | cut -d= -f2- || true)"
                  s_state="$(grep -m1 '^state=' "$STATUS_FILE" 2>/dev/null | cut -d= -f2- || true)"
                  if [ "$s_nonce" = "$nonce" ] && [ "$s_state" = "ok" ]; then
                    echo "OK ($cmd succeeded)"
                    grep -E '^(system|finished)=' "$STATUS_FILE" 2>/dev/null || true
                    exit 0
                  elif [ "$s_nonce" = "$nonce" ] && [ "$s_state" = "failed" ]; then
                    echo "FAILED ($cmd failed). Last 40 log lines:" >&2
                    tail -n 40 "$LOG_FILE" 2>/dev/null >&2 || true
                    exit 1
                  fi
                fi
                sleep 0.5
                waited=$((waited + 1))
              done
              echo "Timed out waiting for host rebuild (check 'container-rebuild status' and 'container-rebuild log')." >&2
              exit 1
              ;;
            status)
              if [ -r "$STATUS_FILE" ]; then
                cat "$STATUS_FILE"
              else
                echo "state=idle"
              fi
              echo "current-system=$(readlink -f /run/current-system 2>/dev/null || echo unknown)"
              ;;
            log)
              lines="''${2:-80}"
              if [ -r "$LOG_FILE" ]; then
                tail -n "$lines" "$LOG_FILE"
              else
                echo "(no rebuild log yet)"
              fi
              ;;
            diff)
              if [ -r "$LAST_GOOD" ]; then
                diff -u "$LAST_GOOD" "$LOCAL_NIX" || true
              else
                echo "(no previous applied local.nix to diff against; showing $LOCAL_NIX)"
                cat "$LOCAL_NIX"
              fi
              ;;
            -h|--help|"")
              usage
              [ -n "$cmd" ] && exit 0 || exit 1
              ;;
            *)
              echo "Unknown command: $cmd" >&2
              usage >&2
              exit 1
              ;;
          esac
        '';
      };

      # Host worker script: safely validates, evaluates, builds, and optionally switches
      # the container against the pinned host flake source + guest local.nix.
      mkHostRebuildScript =
        name: cfg:
        let
          internal = cfg._internal;
          containerProfile = "/nix/var/nix/profiles/per-container/${name}/system";
          currentLink = "${internal.stateDir}/current-system";
          appliedStamp = "${internal.rebuildDir}/applied-stamp";
        in
        pkgs.writeShellApplication {
          name = "managed-container-rebuild-${name}";
          runtimeInputs = with pkgs; [
            coreutils
            diffutils
            gawk
            gnugrep
            gnused
            nix
            nixos-container
            systemd
          ];
          text = ''
            set -euo pipefail

            MODE="''${1:-request}"
            LOCAL_NIX="${internal.etcNixosDir}/local.nix"
            REBUILD_DIR="${internal.rebuildDir}"
            REQ_FILE="$REBUILD_DIR/request"
            STATUS_FILE="$REBUILD_DIR/status"
            LOG_FILE="$REBUILD_DIR/log"
            LAST_GOOD="$REBUILD_DIR/last-good.nix"
            PREV_GOOD="$REBUILD_DIR/prev-good.nix"
            APPLIED_STAMP="${appliedStamp}"
            CURRENT_LINK="${currentLink}"
            DEFAULT_HASH="$(sha256sum ${defaultLocalNixFile} | awk '{print $1}')"

            write_status() {
              local nonce="$1" action="$2" state="$3" sys="''${4:-}"
              local tmp="$REBUILD_DIR/.status.tmp"
              {
                printf 'nonce=%s\n' "$nonce"
                printf 'action=%s\n' "$action"
                printf 'state=%s\n' "$state"
                printf 'finished=%s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
                [ -n "$sys" ] && printf 'system=%s\n' "$sys"
              } > "$tmp"
              chown root:${internal.adminGroup} "$tmp"
              chmod 0664 "$tmp"
              mv -f "$tmp" "$STATUS_FILE"
            }

            if [ "$MODE" = "sync" ]; then
              if [ ! -f "$LOCAL_NIX" ] || [ -L "$LOCAL_NIX" ]; then
                exit 0
              fi
              local_hash="$(sha256sum "$LOCAL_NIX" | awk '{print $1}')"
              if [ "$local_hash" = "$DEFAULT_HASH" ]; then
                exit 0
              fi
              nonce="sync-$(date +%s)"
              action="apply"
              # Fast path: if the exact (flakeSource + local.nix) was already built, just switch.
              desired_stamp="${flakeSource}:$local_hash"
              if [ -L "$CURRENT_LINK" ] && [ -r "$APPLIED_STAMP" ] && [ "$(cat "$APPLIED_STAMP")" = "$desired_stamp" ]; then
                cached="$(readlink -f "$CURRENT_LINK" || true)"
                if [ -n "$cached" ] && [ -x "$cached/bin/switch-to-configuration" ]; then
                  running="$(nixos-container run ${name} -- readlink -f /run/current-system 2>/dev/null || true)"
                  if [ "$running" = "$cached" ]; then
                    exit 0
                  fi
                  echo "Re-applying cached local.nix system $cached to ${name}..."
                  nix-env -p "${containerProfile}" --set "$cached"
                  nixos-container run ${name} -- "$cached/bin/switch-to-configuration" switch
                  write_status "$nonce" "$action" "ok" "$cached"
                  exit 0
                fi
              fi
            else
              if [ ! -f "$REQ_FILE" ] || [ -L "$REQ_FILE" ]; then
                exit 0
              fi
              nonce="$(grep -m1 '^nonce=' "$REQ_FILE" | cut -d= -f2- || true)"
              action="$(grep -m1 '^action=' "$REQ_FILE" | cut -d= -f2- || true)"
              [ -n "$nonce" ] && [ -n "$action" ] || exit 0
              # Deduplicate if PathChanged fires again for an already-handled nonce.
              if [ -r "$STATUS_FILE" ] && [ "$(grep -m1 '^nonce=' "$STATUS_FILE" | cut -d= -f2- || true)" = "$nonce" ]; then
                exit 0
              fi
            fi

            write_status "$nonce" "$action" "running" ""
            : > "$LOG_FILE"
            chown root:${internal.adminGroup} "$LOG_FILE"
            chmod 0664 "$LOG_FILE"

            run_work() {
              case "$action" in
                check|apply|rollback) ;;
                *)
                  echo "Invalid action: $action"
                  return 1
                  ;;
              esac

              if [ "$action" = "rollback" ]; then
                # If local.nix has unapplied edits differing from last-good.nix, revert to last-good.nix;
                # otherwise step back to prev-good.nix (or the clean default template).
                if [ -f "$LAST_GOOD" ] && [ ! -L "$LAST_GOOD" ] && [ -f "$LOCAL_NIX" ] && ! cmp -s "$LOCAL_NIX" "$LAST_GOOD"; then
                  echo "Reverting unapplied edits in local.nix back to last-good.nix."
                  install -o root -g ${internal.adminGroup} -m 0664 "$LAST_GOOD" "$LOCAL_NIX"
                elif [ -f "$PREV_GOOD" ] && [ ! -L "$PREV_GOOD" ]; then
                  echo "Rolling back applied local.nix to previous generation (prev-good.nix)."
                  install -o root -g ${internal.adminGroup} -m 0664 "$PREV_GOOD" "$LOCAL_NIX"
                else
                  echo "No previous generation available; restoring default local.nix template."
                  install -o root -g ${internal.adminGroup} -m 0664 ${defaultLocalNixFile} "$LOCAL_NIX"
                fi
              fi

              if [ ! -f "$LOCAL_NIX" ] || [ -L "$LOCAL_NIX" ]; then
                echo "Security error: $LOCAL_NIX must be a regular file (symlinks are forbidden)."
                return 1
              fi

              size="$(stat -c %s "$LOCAL_NIX")"
              if [ "$size" -gt 1048576 ]; then
                echo "Error: $LOCAL_NIX exceeds 1 MiB limit ($size bytes)."
                return 1
              fi

              # Copy to a root-owned temp file to prevent TOCTOU swaps during eval.
              tmpdir="$(mktemp -d /run/mc-build-${name}.XXXXXX)"
              trap 'rm -rf -- "$tmpdir"' RETURN
              install -o root -g root -m 0400 "$LOCAL_NIX" "$tmpdir/local.nix"
              local_hash="$(sha256sum "$tmpdir/local.nix" | awk '{print $1}')"

              echo "Evaluating and building container '${name}' ($action)..."
              toplevel="$(
                nix build --impure --no-link --print-out-paths \
                  --extra-experimental-features "nix-command flakes" \
                  --expr "
                    let
                      flake = builtins.getFlake \"path:${flakeSource}\";
                      mc = flake.nixosConfigurations.\"${hostName}\".config._managedContainersInternal.containers.\"${name}\";
                    in
                    mc.mkSystem $tmpdir/local.nix
                  "
              )"

              if [ -z "$toplevel" ] || [ ! -x "$toplevel/bin/switch-to-configuration" ]; then
                echo "Build did not produce a valid NixOS toplevel: $toplevel"
                return 1
              fi

              echo "Built: $toplevel"

              if [ "$action" = "check" ]; then
                echo "Check passed (not applied)."
                printf '%s\n' "$toplevel" > "$tmpdir/out-path"
                return 0
              fi

              mkdir -p "$(dirname "${containerProfile}")"
              nix-env -p "${containerProfile}" --set "$toplevel"
              nix-store --add-root "${currentLink}" --indirect -r "$toplevel" >/dev/null

              echo "Switching running container '${name}'..."
              nixos-container run ${name} -- "$toplevel/bin/switch-to-configuration" switch

              if [ -f "$LAST_GOOD" ] && [ ! -L "$LAST_GOOD" ]; then
                if ! cmp -s "$LAST_GOOD" "$tmpdir/local.nix"; then
                  install -o root -g ${internal.adminGroup} -m 0664 "$LAST_GOOD" "$PREV_GOOD"
                fi
              else
                install -o root -g ${internal.adminGroup} -m 0664 ${defaultLocalNixFile} "$PREV_GOOD"
              fi
              install -o root -g ${internal.adminGroup} -m 0664 "$tmpdir/local.nix" "$LAST_GOOD"
              printf '%s:%s\n' "${flakeSource}" "$local_hash" > "$APPLIED_STAMP"
              printf '%s\n' "$toplevel" > "$tmpdir/out-path"
              echo "Switch complete: $toplevel"
            }

            if run_work >> "$LOG_FILE" 2>&1; then
              out_sys="$(grep -m1 '^Built: ' "$LOG_FILE" | sed 's/^Built: //' || true)"
              write_status "$nonce" "$action" "ok" "$out_sys"
            else
              write_status "$nonce" "$action" "failed" ""
              # In boot-time sync mode, stay non-fatal so a broken local.nix never blocks boot.
              if [ "$MODE" = "sync" ]; then
                echo "managed-container-sync-${name}: local.nix failed to apply; keeping base container running." >&2
                exit 0
              fi
              exit 1
            fi
          '';
        };
    in
    lib.mkIf (selfRebuildContainers != { }) {
      _managedContainersInternal.guestCli = guestCli;

      # Pin the exact flake source and required flake inputs in /nix/store as host GC
      # roots so live container rebuilds never hit GitHub rate limits or re-download sources.
      environment.etc =
        let
          coreInputNames = [
            "flake-parts"
            "import-tree"
            "flake-file"
            "pkgs-by-name-for-flake-parts"
            "nixpkgs"
            "nixpkgs-unstable"
            "nixpkgs-unstable-small"
            "nurpkgs"
            "packages"
            "impermanence"
            "sops-nix"
            "disko"
            "nixos-hardware"
            "home-manager"
            "nix-index-database"
          ];
          coreInputPaths = lib.concatMap (
            k: lib.optional (inputs ? ${k} && inputs.${k} ? outPath) "${inputs.${k}.outPath}"
          ) coreInputNames;
          extraInputPaths = lib.concatLists (
            lib.mapAttrsToList (
              _: cfg:
              map (inp: if builtins.isAttrs inp && inp ? outPath then "${inp.outPath}" else "${inp}") cfg.selfRebuild.pinnedInputs
            ) selfRebuildContainers
          );
          allPinnedPaths = lib.unique ([ "${inputs.self.outPath}" ] ++ coreInputPaths ++ extraInputPaths);
        in
        {
          "managed-containers/flake-source".source = inputs.self.outPath;
          "managed-containers/pinned-inputs".text = lib.concatStringsSep "\n" allPinnedPaths + "\n";
        };

      systemd.tmpfiles.rules = lib.concatLists (
        lib.mapAttrsToList (
          _: cfg:
          let
            internal = cfg._internal;
          in
          [
            "d ${internal.etcNixosDir} 2775 root ${internal.adminGroup} -"
            "d ${internal.rebuildDir} 2775 root ${internal.adminGroup} -"
            "f ${internal.etcNixosDir}/README.md 0444 root root -"
            # Seed local.nix only if absent (`C` copies if target doesn't exist).
            "C ${internal.etcNixosDir}/local.nix 0664 root ${internal.adminGroup} - ${defaultLocalNixFile}"
          ]
        ) selfRebuildContainers
      );

      # Inject /etc/nixos, /run/container-rebuild, and README.md into each container.
      # (guestCli is included via container.nix baseModules so it persists across live switches.)
      containers = lib.mapAttrs (
        name: cfg:
        let
          internal = cfg._internal;
        in
        {
          bindMounts = {
            "/etc/nixos" = {
              hostPath = internal.etcNixosDir;
              isReadOnly = false;
            };
            "/etc/nixos/README.md" = {
              hostPath = toString (mkReadme name cfg);
              isReadOnly = true;
            };
            "/run/container-rebuild" = {
              hostPath = internal.rebuildDir;
              isReadOnly = false;
            };
          };
        }
      ) selfRebuildContainers;

      systemd.paths = lib.mapAttrs' (
        name: cfg:
        lib.nameValuePair "managed-container-rebuild-${name}" {
          description = "Watch self-rebuild requests for managed container ${name}";
          wantedBy = [ "multi-user.target" ];
          pathConfig = {
            PathChanged = "${cfg._internal.rebuildDir}/request";
            Unit = "managed-container-rebuild-${name}.service";
          };
        }
      ) selfRebuildContainers;

      systemd.services =
        (lib.mapAttrs' (
          name: cfg:
          let
            internal = cfg._internal;
          in
          lib.nameValuePair "container@${name}" {
            preStart = lib.mkAfter ''
              ${pkgs.coreutils}/bin/install -d -m 2775 -o root -g ${internal.adminGroup} \
                ${lib.escapeShellArg internal.etcNixosDir} \
                ${lib.escapeShellArg internal.rebuildDir}
              ${pkgs.coreutils}/bin/chown root:${internal.adminGroup} \
                ${lib.escapeShellArg internal.etcNixosDir} \
                ${lib.escapeShellArg internal.rebuildDir}
              ${pkgs.coreutils}/bin/chmod 2775 \
                ${lib.escapeShellArg internal.etcNixosDir} \
                ${lib.escapeShellArg internal.rebuildDir}
              if [ ! -e ${lib.escapeShellArg "${internal.etcNixosDir}/README.md"} ]; then
                ${pkgs.coreutils}/bin/install -m 0444 -o root -g root /dev/null ${lib.escapeShellArg "${internal.etcNixosDir}/README.md"}
              fi
              if [ ! -e ${lib.escapeShellArg "${internal.etcNixosDir}/local.nix"} ]; then
                ${pkgs.coreutils}/bin/install -m 0664 -o root -g ${internal.adminGroup} ${defaultLocalNixFile} ${lib.escapeShellArg "${internal.etcNixosDir}/local.nix"}
              fi
            '';
          }
        ) selfRebuildContainers)
        // (lib.mapAttrs' (
          name: cfg:
          let
            script = mkHostRebuildScript name cfg;
          in
          lib.nameValuePair "managed-container-rebuild-${name}" {
            description = "Host-validated NixOS rebuild for managed container ${name}";
            after = [ "container@${name}.service" ];
            requires = [ "container@${name}.service" ];
            serviceConfig = {
              Type = "oneshot";
              ExecStart = "${lib.getExe script} request";
            };
          }
        ) selfRebuildContainers)
        // (lib.mapAttrs' (
          name: cfg:
          let
            script = mkHostRebuildScript name cfg;
          in
          lib.nameValuePair "managed-container-sync-${name}" {
            description = "Re-apply /etc/nixos/local.nix after container@${name} starts";
            wantedBy = [
              "multi-user.target"
              "container@${name}.service"
            ];
            after = [ "container@${name}.service" ];
            bindsTo = [ "container@${name}.service" ];
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
              ExecStart = "${lib.getExe script} sync";
            };
          }
        ) selfRebuildContainers);
    };
}
