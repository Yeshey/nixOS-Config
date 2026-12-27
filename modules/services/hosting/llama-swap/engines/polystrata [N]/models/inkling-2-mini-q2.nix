# Monitor live prefill/decode: curl -N http://hyrulecastle.tailb6874b.ts.net:9090/logs/stream/polystrata/inkling-2-mini-q2
# Active model stats (JSON):   curl -s http://hyrulecastle.tailb6874b.ts.net:9090/upstream/polystrata/inkling-2-mini-q2/v1/status | jq
# Monitor Web UI (active):     http://hyrulecastle.tailb6874b.ts.net:9090/upstream/polystrata/inkling-2-mini-q2/
# Unload / abort stuck job:    curl -s http://hyrulecastle.tailb6874b.ts.net:9090/unload
{ inputs, ... }:
{
  flake.modules.nixos.polystrata-inkling-2-mini-q2 =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    let
      ls = inputs.self.lib.llamaSwap;
      polyCacheDir = inputs.self.lib.polystrata.cacheDir;
      modelId = "polystrata/inkling-2-mini-q2";
      aliases = [ "inkling-2-mini" ];
      slug = "inkling-2-mini-gsq-rco-q2_k_xl";
      stateDir = "${polyCacheDir}/${slug}";
      modelPath = "${ls.modelDir}/Inkling-2-Mini-GSQ-RCO-Q2_K_XL.gguf";
      # ISTA-DASLab GSQ-RCO Q2_K_XL (9.79 GB, 98.0% base quality): sweet spot for 6 GB VRAM + 16 GB RAM.
      modelUrl = "https://huggingface.co/ISTA-DASLab/Inkling-2-Mini-GSQ-RCO-GGUF/resolve/main/Inkling-2-Mini-GSQ-RCO-Q2_K_XL.gguf";
      mmprojPath = "${ls.modelDir}/Inkling-2-Mini-mmproj-F16.gguf";
      mmprojUrl = "https://huggingface.co/unsloth/Inkling-2-Mini-GGUF/resolve/main/mmproj-F16.gguf";
      polyCfg = config.services.llama-swap-engines.polystrata;
      polyPkg = polyCfg.package;

      serverConfig = pkgs.writeText "polystrata-${slug}-config.json" (
        builtins.toJSON {
          exe = "${polyPkg}/bin/strata-poly";
          arch = "inkling2_loop";
          model_name = modelId;
          inherit aliases;
          tokenizer = "${stateDir}/tokenizer";
          allowed_hosts = polyCfg.allowedHosts;
          args = [
            "--model"
            modelPath
            "--serve"
            "--max-context"
            "131072"
            "--kv"
            "q8_0"
            # GSQ-RCO already uses calibrated attention quants; keep exact file types for zero quality loss.
            "--attn-requant"
            "off"
            "--loop-bf16"
            # Turing (sm_75) int8 tensor-core prompt GEMM (+30% cold prefill on RTX 2060).
            "--prompt-int8"
            "--vram-reserve-mib"
            "384"
            # Pin remaining ~4.5 GiB of experts in host RAM for 12.7 GB/s PCIe DMA (4x faster than file streaming).
            "--ram-experts-mib"
            "-1"
            "--prompt-cache"
            "6"
            "--radix-prefix"
            "--shared-prefix-mib"
            "512"
            "--shared-prefix-dir"
            "${stateDir}/shared-prefix"
            "--conversation-cache-mib"
            "512"
            "--conversation-cache-min-free-mib"
            "2560"
            "--park-checkpoints"
            "2"
            "--conversation-cache-dir"
            "${stateDir}/conv-cache"
            "--conversation-cache-disk-mib"
            "2048"
            # Quality-safe routing: never drop tail experts.
            "--tail-skip"
            "0"
            "--expert-profile"
            "${stateDir}/experts.prof"
          ]
          ++ lib.optionals (polyCfg.threads != null) [
            "--threads"
            (toString polyCfg.threads)
          ];
          env = {
            STRATA_ROUTE_TAIL_SKIP = "0";
            STRATA_ROUTE_PRIOR = "0";
            STRATA_KVA = "0";
            STRATA_EXPERT_CPU_SHARE = "0";
          };
          # strata-poly disables MODEL_CARD_SAMPLING and defaults to temperature=0.0 (greedy),
          # which causes verbatim reasoning loops when clients (e.g. pi) omit temperature.
          # Use "stop" (not "recover", whose recovery prompt hardcodes Qwen <|im_start|> headers).
          reasoning_loop_recovery = "stop";
          sampling = {
            temperature = 1.0;
            top_p = 1.0;
            top_k = 0;
            min_p = 0.0;
            presence_penalty = 0.4;
            penalty_last_n = 256;
          };
          vision = {
            exe = "${polyPkg}/bin/strata-vision";
            mmproj = mmprojPath;
            model = modelPath;
            # Run vision encoder elastically on CPU (0 MiB VRAM overhead, full expert cache preserved).
            gpu = false;
            elastic = true;
            max_tokens = 512;
          }
          // lib.optionalAttrs (polyCfg.threads != null) {
            threads = polyCfg.threads;
          };
        }
      );

      startScript = pkgs.writeShellScript "llama-swap-start-polystrata-inkling-2-mini-q2" ''
        set -euo pipefail
        port="$1"

        ${ls.mkEnsureFile {
          inherit pkgs lib;
          path = modelPath;
          url = modelUrl;
          label = "Inkling 2 Mini (ISTA-DASLab GSQ-RCO Q2_K_XL, 9.79 GB)";
        }}

        ${ls.mkEnsureFile {
          inherit pkgs lib;
          path = mmprojPath;
          url = mmprojUrl;
          label = "Inkling 2 Mini vision projector (mmproj-F16, 639 MB)";
        }}

        ${pkgs.coreutils}/bin/mkdir -p ${lib.escapeShellArg stateDir}
        ${pkgs.coreutils}/bin/install -d -m 0700 ${lib.escapeShellArg "${stateDir}/shared-prefix"} ${lib.escapeShellArg "${stateDir}/conv-cache"}
        if [ ! -f ${lib.escapeShellArg "${stateDir}/tokenizer/vocab.json"} ]; then
          (
            ${pkgs.util-linux}/bin/flock -x 9
            if [ ! -f ${lib.escapeShellArg "${stateDir}/tokenizer/vocab.json"} ]; then
              ${polyPkg}/bin/polystrata-extract-tokenizer \
                ${lib.escapeShellArg modelPath} \
                ${lib.escapeShellArg stateDir}
            fi
          ) 9>${lib.escapeShellArg "${stateDir}/.tokenizer.lock"}
        fi

        exec ${polyPkg}/bin/polystrata-serve \
          --engine strata \
          --config ${lib.escapeShellArg serverConfig} \
          --host 127.0.0.1 \
          --port "$port" \
          --no-api-key
      '';
    in
    {
      imports = [ inputs.self.modules.nixos.llama-swap-polystrata ];

      services.llama-swap.settings.models.${modelId} = {
        name = "PolyStrata · Inkling 2 Mini (GSQ-RCO Q2_K_XL)";
        description = "26.4B looped MoE (3 loops) · 9.79 GB GSQ-RCO (98.0% quality) · 128K q8_0 KV · CPU elastic vision";
        inherit aliases;
        useModelName = modelId;
        proxy = "http://127.0.0.1:\${PORT}";
        checkEndpoint = "/health";
        cmd = "${startScript} \${PORT}";
        metadata = {
          engine = "polystrata";
          quant = "GSQ-RCO-Q2_K_XL";
          loops = 3;
          context = 131072;
          vision = true;
        };
      }
      // lib.optionalAttrs (polyCfg.ttl != null) {
        ttl = polyCfg.ttl;
      };
    };
}
