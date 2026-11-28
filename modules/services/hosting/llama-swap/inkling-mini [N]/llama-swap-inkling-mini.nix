{ inputs, ... }:
{
  flake.modules.nixos.llama-swap-inkling-mini =
    { config, pkgs, lib, ... }:
    let
      cfg = config.custom.inklingMini;
      hfHome = "/var/cache/llama-swap/huggingface";

      cudaGlobal = config.nixpkgs.config.cudaSupport or false;
      nvidiaDriver = lib.elem "nvidia" (config.services.xserver.videoDrivers or [ ]);
      cudaEnabled = cudaGlobal || nvidiaDriver;

      upstream = inputs.llama-cpp.packages.${pkgs.stdenv.hostPlatform.system};

      # AMD and other hosts take the vulkan build. RTX 2060 is sm_75; one arch
      # keeps the CUDA compile small. NVML is only a build-time header.
      llamaPackage =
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
              ++ lib.optionals cudaEnabled [
                "-DCMAKE_CUDA_ARCHITECTURES=75"
                "-DGGML_CUDA_FA_QUANTS=q8_0-q8_0"
              ];
          });
    in
    {
      imports = [ inputs.self.modules.nixos.llama-swap ];

      options.custom.inklingMini = {
        file = lib.mkOption {
          type = lib.types.str;
          default = "Inkling-2-Mini-UD-IQ3_XXS.gguf";
          description = "File inside unsloth/Inkling-2-Mini-GGUF. Root quants need this Unsloth build.";
        };
        # Per-host placement. Default is the 6 GB NVIDIA starting point.
        args = lib.mkOption {
          type = lib.types.str;
          default = "-ngl 99 -c 8192 -ub 64 -t 6 -tb 12 -ot 'blk\\.([0-5]|1[4-9]|2[0-3])\\.ffn_.*_exps\\.=CPU'";
        };
      };

      config = {
        users.users.llama-swap.extraGroups = lib.optionals cudaEnabled [ "video" "render" ];

        # Base module sets 900 without mkDefault, so this has to win outright.
        # First load can be long when the GGUF is not cached yet.
        services.llama-swap.settings.healthCheckTimeout = lib.mkForce 1800;

        services.llama-swap.settings.models."inkling-2-mini" = {
          proxy = "http://127.0.0.1:\${PORT}";
          cmd = ''
            ${lib.getExe' llamaPackage "llama-server"} \
              --hf-repo unsloth/Inkling-2-Mini-GGUF --hf-file ${cfg.file} \
              --host 127.0.0.1 --port ''${PORT} \
              --no-webui --jinja -fit off -np 1 \
              -fa on -ctk q8_0 -ctv q8_0 \
              --temp 1.0 --top-p 1.0 --top-k 0 --min-p 0.0 \
              ${cfg.args}
          '';
          ttl = 300; # loads on first request, unloads after 5 min idle
          env = [
            "HF_HOME=${hfHome}"
            "LLAMA_CACHE=${hfHome}/hub"
          ];
        };

        systemd.services.llama-swap = {
          serviceConfig = lib.optionalAttrs cudaEnabled {
            SupplementaryGroups = [ "video" "render" ];
          };
          environment.HF_HOME = hfHome;
        };
      };
    };
}
