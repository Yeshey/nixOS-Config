{ inputs, ... }:
let
  cacheDir = "/var/cache/llama-swap/polystrata";

  polystrataEngine = {
    key = "flake.modules.nixos.llama-swap-polystrata:base";
    imports = [
      (
        {
          config,
          pkgs,
          lib,
          ...
        }:
        let
          cfg = config.services.llama-swap-engines.polystrata;
          # Upstream recommends CUDA 13.0 (tools/nix/flake.nix: avoids 13.2.x sm_120 miscompiles).
          cudaPackages = pkgs.cudaPackages_13_0;
          cudaArchs = lib.concatStringsSep ";" cfg.cudaArchitectures;

          # Merged CUDA 13.0 root for CMake's FindCUDAToolkit (nvcc, headers, cudart, cuBLAS, driver stub).
          cudaRoot = pkgs.symlinkJoin {
            name = "polystrata-cuda-root";
            paths = [
              cudaPackages.cuda_nvcc
              cudaPackages.cuda_cudart
              cudaPackages.cuda_cccl
              cudaPackages.libcublas.dev
              cudaPackages.libcublas.include
              cudaPackages.libcublas.lib
              cudaPackages.libcublas.stubs
            ];
          };

          runtimeLibs = [
            (lib.getLib cudaPackages.libcublas)
            (lib.getLib cudaPackages.cuda_cudart)
            (lib.getLib cudaPackages.backendStdenv.cc.cc.lib)
          ];

          pythonEnv = pkgs.python3.withPackages (
            ps: with ps; [
              numpy
              jinja2
              regex
              pyyaml
              tqdm
              requests
              pillow
              psutil
            ]
          );

          defaultPkg = cudaPackages.backendStdenv.mkDerivation {
            pname = "polystrata";
            version = inputs.polystrata.shortRev or "unstable";

            src = inputs.polystrata;

            # When host RAM cannot hold Qwen4's 11.5 GB PLE n-gram table alongside cold experts,
            # every token does 16 random 72-byte mmap lookups into shard 2. Under Linux/btrfs
            # default MADV_NORMAL, each fault pulls 4 MiB readahead (~64 MiB/tok, 1024x read
            # amplification), thrashing the SSD and evicting cold experts from page cache.
            # Marking the un-warmed PLE region MADV_RANDOM drops per-token PLE I/O to ~64 KiB.
            postPatch = ''
              substituteInPlace engine/src/poly/qwen4.cpp \
                --replace-fail \
                  'if (!should_warm_ple_table(avail, total, pending_cold)) return;' \
                  'if (!should_warm_ple_table(avail, total, pending_cold)) {
              #if defined(__linux__)
                      const uintptr_t a = (uintptr_t) ple_table_ & ~uintptr_t(4095);
                      const uintptr_t b = ((uintptr_t) (ple_table_ + total) + 4095u) & ~uintptr_t(4095);
                      if (b > a) (void) madvise((void*) a, b - a, MADV_RANDOM);
              #endif
                      return;
                  }'
            '';

            nativeBuildInputs = [
              pkgs.cmake
              pkgs.ninja
              pkgs.makeWrapper
            ];

            buildInputs = [
              cudaPackages.cuda_cudart
              cudaPackages.libcublas
              cudaPackages.cuda_cccl
            ];

            dontUseCmakeConfigure = true;

            buildPhase = ''
              runHook preBuild

              export CUDA_HOME="${cudaRoot}"
              export CUDAToolkit_ROOT="${cudaRoot}"
              export CUDAHOSTCXX="${cudaPackages.backendStdenv.cc}/bin/c++"

              cmake -G Ninja -S engine -B build-poly \
                -DCMAKE_BUILD_TYPE=Release \
                -DSTRATA_ENABLE_CUDA=ON \
                -DSTRATA_BUILD_TESTS=OFF \
                -DSTRATA_NATIVE_EXPERTS=ON \
                -DSTRATA_PORTABLE=ON \
                -DCUDAToolkit_ROOT="${cudaRoot}" \
                -DCMAKE_CUDA_COMPILER="${cudaRoot}/bin/nvcc" \
                -DCMAKE_CUDA_HOST_COMPILER="${cudaPackages.backendStdenv.cc}/bin/c++" \
                -DCMAKE_CUDA_ARCHITECTURES="${cudaArchs}"
              cmake --build build-poly --target strata-poly -j "$NIX_BUILD_CORES"

              cmake -G Ninja -S terminal/tools/vision -B build-vision \
                -DCMAKE_BUILD_TYPE=Release \
                -DSTRATA_VISION_CUDA=ON \
                -DSTRATA_PORTABLE=ON \
                -DCUDAToolkit_ROOT="${cudaRoot}" \
                -DCMAKE_CUDA_COMPILER="${cudaRoot}/bin/nvcc" \
                -DCMAKE_CUDA_HOST_COMPILER="${cudaPackages.backendStdenv.cc}/bin/c++" \
                -DCMAKE_CUDA_ARCHITECTURES="${cudaArchs}"
              cmake --build build-vision --target strata-vision -j "$NIX_BUILD_CORES"

              runHook postBuild
            '';

            installPhase = ''
              runHook preInstall

              mkdir -p "$out/bin" "$out/share/polystrata"
              install -m 0755 build-poly/strata-poly "$out/bin/strata-poly"
              install -m 0755 build-vision/bin/strata-vision "$out/bin/strata-vision"
              cp -r terminal "$out/share/polystrata/terminal"

              cat > "$out/bin/polystrata-serve" <<EOF
              #!${pkgs.runtimeShell}
              export PYTHONPATH="$out/share/polystrata/terminal\''${PYTHONPATH:+:\$PYTHONPATH}"
              exec ${pythonEnv}/bin/python3 -B "$out/share/polystrata/terminal/serve/server.py" "\$@"
              EOF
              chmod 0755 "$out/bin/polystrata-serve"

              cat > "$out/bin/polystrata-extract-tokenizer" <<EOF
              #!${pkgs.runtimeShell}
              export PYTHONPATH="$out/share/polystrata/terminal/tools:$out/share/polystrata/terminal\''${PYTHONPATH:+:\$PYTHONPATH}"
              exec ${pythonEnv}/bin/python3 -B -c 'import sys, strata_tokenizer as ST; ST.extract(sys.argv[1], sys.argv[2])' "\$@"
              EOF
              chmod 0755 "$out/bin/polystrata-extract-tokenizer"

              runHook postInstall
            '';

            postFixup = ''
              # Keep executable basename as "strata-poly" so server.py's poly_engine(cfg) detects it.
              wrapProgram "$out/bin/strata-poly" \
                --prefix LD_LIBRARY_PATH : "${lib.makeLibraryPath runtimeLibs}:/run/opengl-driver/lib"
              wrapProgram "$out/bin/strata-vision" \
                --prefix LD_LIBRARY_PATH : "${lib.makeLibraryPath runtimeLibs}:/run/opengl-driver/lib"
            '';

            meta = {
              description = "PolyStrata CUDA inference engine (strata-poly, strata-vision, HTTP server)";
              homepage = "https://github.com/simplexai-labs/PolyStrata";
              platforms = [ "x86_64-linux" ];
              mainProgram = "strata-poly";
            };
          };
        in
        {
          imports = [ inputs.self.modules.nixos.llama-swap ];

          options.services.llama-swap-engines.polystrata = {
            package = lib.mkOption {
              type = lib.types.package;
              default = defaultPkg;
              description = "PolyStrata package used by llama-swap polystrata model modules.";
            };
            cudaArchitectures = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ "75" "86" "89" "120" ];
              description = "CUDA SM architectures passed to CMAKE_CUDA_ARCHITECTURES when compiling PolyStrata from source.";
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
              description = "Extra Host header names accepted by PolyStrata server.py via config allowed_hosts.";
            };
            threads = lib.mkOption {
              type = lib.types.nullOr lib.types.int;
              default = null;
              description = "Optional CPU thread cap for CPU experts and elastic vision (--threads). Null lets PolyStrata auto-select.";
            };
            ttl = lib.mkOption {
              type = lib.types.nullOr lib.types.int;
              default = null;
              description = "Optional idle unload TTL override in seconds for PolyStrata models in llama-swap (null inherits globalTTL).";
            };
          };

          config = {
            environment.systemPackages = [ config.services.llama-swap-engines.polystrata.package ];

            systemd.tmpfiles.rules = [
              "d ${cacheDir} 0750 llama-swap llama-swap -"
            ];
          };
        }
      )
    ];
  };
in
{
  flake.lib.polystrata = {
    inherit cacheDir;
  };

  flake.modules.nixos.llama-swap-polystrata = polystrataEngine;
  flake.modules.nixos.polystrata = polystrataEngine;
}
