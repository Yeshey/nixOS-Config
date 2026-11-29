{ inputs, ... }:
{
  flake.modules.nixos.llama-swap-llama-cpp = {
    key = "flake.modules.nixos.llama-swap-llama-cpp:base";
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
          upstream = inputs.llama-cpp.packages.${pkgs.stdenv.hostPlatform.system};
          cudaArch = config.services.llama-swap-engines.llama-cpp.cudaArchitectures;

          # No UI: --no-webui is used anyway. webui = null skips building the npm derivation.
          # Single CUDA arch + no tests/examples keeps local CUDA builds fast.
          defaultPkg =
            ((if cudaEnabled then upstream.cuda else upstream.vulkan or upstream.default).override {
              useWebUi = false;
            }).overrideAttrs
              (old: {
                webui = null;
                doCheck = false;
                buildInputs =
                  (old.buildInputs or [ ]) ++ lib.optional cudaEnabled pkgs.cudaPackages.cuda_nvml_dev;
                cmakeFlags =
                  (lib.filter (f: !lib.hasPrefix "-DCMAKE_CUDA_ARCHITECTURES" f) (old.cmakeFlags or [ ]))
                  ++ [
                    "-DLLAMA_USE_PREBUILT_UI=OFF"
                    "-DLLAMA_BUILD_TESTS=OFF"
                    "-DLLAMA_BUILD_EXAMPLES=OFF"
                  ]
                  ++ lib.optional cudaEnabled "-DCMAKE_CUDA_ARCHITECTURES=${cudaArch}";
              });
        in
        {
          imports = [ inputs.self.modules.nixos.llama-swap ];

          options.services.llama-swap-engines.llama-cpp = {
            cudaArchitectures = lib.mkOption {
              type = lib.types.str;
              default = "75";
              description = "CMake CUDA architecture(s) to compile mainline llama.cpp for (75 = Turing / RTX 2060).";
            };

            package = lib.mkOption {
              type = lib.types.package;
              default = defaultPkg;
              description = "Mainline llama.cpp package used by llama-swap llama-cpp model modules.";
            };
          };

          config = {
            # Exposes llama-server / llama-bench on PATH for manual tuning.
            environment.systemPackages = [ config.services.llama-swap-engines.llama-cpp.package ];
          };
        }
      )
    ];
  };
}
