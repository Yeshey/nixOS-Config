{ inputs, ... }:
let
  modelDir = "/var/cache/llama-swap/models";
  hfDir = "/var/cache/llama-swap/huggingface";
in
{
  flake.lib.llamaSwap = {
    inherit modelDir;

    hasCuda =
      config: lib:
      (config.nixpkgs.config.cudaSupport or false)
      || (lib.elem "nvidia" (config.services.xserver.videoDrivers or [ ]));

    # Shell snippet ensuring a model file exists on disk with an exclusive lock so
    # concurrent cold starts cannot corrupt a download.
    mkEnsureFile =
      {
        pkgs,
        lib,
        path,
        url,
        label ? builtins.baseNameOf path,
      }:
      let
        dir = builtins.dirOf path;
        lockFile = "${dir}/.${builtins.baseNameOf path}.lock";
      in
      ''
        ${pkgs.coreutils}/bin/mkdir -p ${lib.escapeShellArg dir}
        if [ ! -f ${lib.escapeShellArg path} ]; then
          (
            ${pkgs.util-linux}/bin/flock -x 9
            if [ ! -f ${lib.escapeShellArg path} ]; then
              echo "Downloading ${label}..." >&2
              ${pkgs.curl}/bin/curl -fsSL --retry 5 --retry-delay 5 -C - \
                -o ${lib.escapeShellArg "${path}.part"} ${lib.escapeShellArg url}
              ${pkgs.coreutils}/bin/mv ${lib.escapeShellArg "${path}.part"} ${lib.escapeShellArg path}
            fi
          ) 9>${lib.escapeShellArg lockFile}
        fi
      '';
  };

  flake.modules.nixos.llama-swap = {
    key = "flake.modules.nixos.llama-swap:base";
    imports = [
      (
        {
          config,
          pkgs,
          lib,
          ...
        }:
        let
          port = 9090;
          stateDir = "/var/lib/llama-swap";
          cacheDir = "/var/cache/llama-swap";

          cudaEnabled = inputs.self.lib.llamaSwap.hasCuda config lib;
          gpuEnabled = cudaEnabled || (config.hardware.graphics.enable or false);
          hasBtrfs = lib.any (fs: (fs.fsType or "") == "btrfs") (lib.attrValues (config.fileSystems or { }));

          # Disable btrfs compression (+m / NOCOMPRESS) on model cache directories so new downloads
          # inherit it (even under mount option compress-force=zstd) while preserving CoW & checksums,
          # and retroactively decompress any existing large (>100M) model files once.
          ensureUncompressed = pkgs.writeShellScript "llama-swap-btrfs-nocompress" ''
            set -euo pipefail

            for dir in ${lib.escapeShellArg modelDir} ${lib.escapeShellArg hfDir}; do
              ${pkgs.coreutils}/bin/mkdir -p "$dir"
              ${pkgs.coreutils}/bin/chown llama-swap:llama-swap "$dir"
              ${pkgs.coreutils}/bin/chmod 0750 "$dir"
            done

            # Mark directories + subdirectories +m so newly created files inherit NOCOMPRESS.
            while IFS= read -r -d "" d; do
              ${pkgs.e2fsprogs}/bin/chattr +m "$d" 2>/dev/null || true
            done < <(${pkgs.findutils}/bin/find ${lib.escapeShellArg modelDir} ${lib.escapeShellArg hfDir} -type d -print0)

            # Retroactively mark & decompress existing model weights (>100 MiB) not yet flagged +m.
            while IFS= read -r -d "" f; do
              attrs="$(${pkgs.e2fsprogs}/bin/lsattr -d "$f" 2>/dev/null | ${pkgs.gawk}/bin/awk '{print $1}')"
              case "$attrs" in
                *m*) ;;
                *)
                  echo "Marking +m and decompressing existing btrfs model file: $f" >&2
                  ${pkgs.e2fsprogs}/bin/chattr +m "$f" || true
                  ${pkgs.btrfs-progs}/bin/btrfs filesystem defragment --nocomp "$f" || true
                  ;;
              esac
            done < <(${pkgs.findutils}/bin/find ${lib.escapeShellArg modelDir} ${lib.escapeShellArg hfDir} -type f -size +100M -print0)
          '';
        in
        {
          users.groups.llama-swap = { };
          users.users.llama-swap = {
            isSystemUser = true;
            group = "llama-swap";
            extraGroups = lib.optionals gpuEnabled [
              "video"
              "render"
            ];
          };

          services.llama-swap = {
            enable = true;
            package = pkgs.unstable.llama-swap;
            listenAddress = "0.0.0.0";
            inherit port;
            openFirewall = true;

            settings = {
              healthCheckTimeout = lib.mkDefault 1800;
              globalTTL = lib.mkDefault 900;
              sendLoadingState = lib.mkDefault true;
              logLevel = "info";
            };
          };

          systemd.tmpfiles.rules = [
            "d ${modelDir} 0750 llama-swap llama-swap -"
            "d ${hfDir} 0750 llama-swap llama-swap -"
          ];

          # Upstream sets these without mkDefault, so overrides need mkForce.
          systemd.services.llama-swap = {
            serviceConfig = {
              DynamicUser = lib.mkForce false;
              PrivateUsers = lib.mkForce false;
              # CUDA/NVRTC JIT and Vulkan shader compilation need W+X mappings.
              MemoryDenyWriteExecute = lib.mkForce false;
              WorkingDirectory = lib.mkForce stateDir;
              User = "llama-swap";
              Group = "llama-swap";
              StateDirectory = "llama-swap";
              CacheDirectory = lib.mkForce "llama-swap";
              TimeoutStartSec = lib.mkDefault "10min";
              # Let models use 100% of idle CPU/IO, while ensuring the desktop
              # compositor and user apps always preempt inference and survive OOM.
              Nice = lib.mkDefault 10;
              IOSchedulingClass = lib.mkDefault "best-effort";
              IOSchedulingPriority = lib.mkDefault 6;
              OOMScoreAdjust = lib.mkDefault 500;
              # Allow normal cold/init pages to compress into zswap without throttling
              # headless/WoL full-context runs, while blocking runaway multi-GB disk-swap thrashing.
              MemorySwapMax = lib.mkDefault "4G";
            }
            // lib.optionalAttrs hasBtrfs {
              ExecStartPre = [ "+${ensureUncompressed}" ];
            }
            // lib.optionalAttrs gpuEnabled {
              SupplementaryGroups = [
                "video"
                "render"
              ];
              # Allow CUDA pinned host allocations (e.g. PolyStrata BasinKV host KV tier).
              LimitMEMLOCK = lib.mkDefault "infinity";
            };

            environment = {
              HOME = stateDir;
              XDG_CACHE_HOME = cacheDir;
              XDG_DATA_HOME = stateDir;
            };
          };
        }
      )
    ];
  };
}