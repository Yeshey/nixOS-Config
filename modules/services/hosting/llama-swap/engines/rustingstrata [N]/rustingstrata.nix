{ inputs, ... }:
let
  rustingstrataEngine = {
    key = "flake.modules.nixos.llama-swap-rustingstrata:base";
    imports = [
      (
        {
          config,
          pkgs,
          lib,
          ...
        }:
        let
          cudaEnabled = inputs.self.lib.llamaSwap.hasCuda config lib;

          runtimeLibs = [
            (lib.getLib pkgs.vulkan-loader)
          ]
          ++ lib.optional cudaEnabled (lib.getLib pkgs.cudaPackages.cuda_nvrtc);

          defaultPkg = pkgs.rustPlatform.buildRustPackage {
            pname = "rustingstrata";
            version = inputs.rustingstrata.shortRev or "unstable";
            src = inputs.rustingstrata;

            cargoLock.lockFile = "${inputs.rustingstrata}/Cargo.lock";

            nativeBuildInputs = [
              pkgs.pkg-config
              pkgs.makeWrapper
            ];

            buildInputs = [
              pkgs.oniguruma
            ];

            env = {
              RUSTONIG_SYSTEM_LIBONIG = "1";
              CARGO_PROFILE_RELEASE_DEBUG = "0";
            }
            // lib.optionalAttrs pkgs.stdenv.hostPlatform.isx86_64 {
              # Overrides upstream .cargo/config.toml (-C target-cpu=native) for reproducible AVX2+FMA builds.
              RUSTFLAGS = "-C target-cpu=x86-64-v3";
            };

            doCheck = false;

            postFixup = ''
              wrapProgram $out/bin/rustingstrata \
                --prefix LD_LIBRARY_PATH : "${lib.makeLibraryPath runtimeLibs}:/run/opengl-driver/lib" \
                ${lib.optionalString cudaEnabled ''--set-default STRATA_NVRTC "${lib.getLib pkgs.cudaPackages.cuda_nvrtc}/lib/libnvrtc.so"''} \
                --set-default STRATA_NO_UPDATE_CHECK 1
            '';

            meta.mainProgram = "rustingstrata";
          };
        in
        {
          imports = [ inputs.self.modules.nixos.llama-swap ];

          options.services.llama-swap-engines.rustingstrata = {
            package = lib.mkOption {
              type = lib.types.package;
              default = defaultPkg;
              description = "RustingStrata package used by llama-swap rustingstrata model modules.";
            };
            allowedHosts = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default =
                let
                  host = config.networking.hostName;
                in
                [
                  host
                  "${host}.local"
                  "${host}.tailb6874b.ts.net"
                ];
              description = "Extra Host header names accepted by RustingStrata via STRATA_ALLOWED_HOSTS when reached through llama-swap over Tailscale/LAN.";
            };
            ramMargin = lib.mkOption {
              type = lib.types.int;
              default = 2560;
              description = "Host RAM left free for the OS in MB (--ram-margin).";
            };
            threads = lib.mkOption {
              type = lib.types.nullOr lib.types.int;
              default = null;
              description = "Optional CPU thread cap for expert work (--threads). Null lets RustingStrata auto-select.";
            };
            ttl = lib.mkOption {
              type = lib.types.int;
              default = 14400;
              description = "Idle unload TTL in seconds for RustingStrata models in llama-swap (4h default keeps KV cache warm across breaks; 0 disables idle unload).";
            };
          };

          config = {
            environment.systemPackages = [ config.services.llama-swap-engines.rustingstrata.package ];
            systemd.services.llama-swap.environment.STRATA_ALLOWED_HOSTS =
              lib.concatStringsSep "," config.services.llama-swap-engines.rustingstrata.allowedHosts;
          };
        }
      )
    ];
  };
in
{
  flake.modules.nixos.llama-swap-rustingstrata = rustingstrataEngine;
  flake.modules.nixos.rustingstrata = rustingstrataEngine;
}
