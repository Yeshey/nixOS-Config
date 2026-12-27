# Monitor live prefill/decode: curl -N http://hyrulecastle.tailb6874b.ts.net:9090/logs/stream/polystrata/inkling-2-mini-iq3
# Active model stats (JSON):   curl -s http://hyrulecastle.tailb6874b.ts.net:9090/upstream/polystrata/inkling-2-mini-iq3/v1/status | jq
# Monitor Web UI (active):     http://hyrulecastle.tailb6874b.ts.net:9090/upstream/polystrata/inkling-2-mini-iq3/
# Unload / abort stuck job:    curl -s http://hyrulecastle.tailb6874b.ts.net:9090/unload
{ inputs, ... }:
{
  flake.modules.nixos.polystrata-inkling-2-mini-iq3 =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    let
      ls = inputs.self.lib.llamaSwap;
      polyCacheDir = inputs.self.lib.polystrata.cacheDir;
      modelId = "polystrata/inkling-2-mini-iq3";
      aliases = [ "inkling-2-mini-hq" ];
      slug = "inkling-2-mini-gsq-rco-iq3_s";
      stateDir = "${polyCacheDir}/${slug}";
      modelPath = "${ls.modelDir}/Inkling-2-Mini-GSQ-RCO-IQ3_S.gguf";
      # ISTA-DASLab GSQ-RCO IQ3_S (11.43 GB, 99.2% base quality): higher quality & smaller than Unsloth UD-IQ3_XXS.
      modelUrl = "https://huggingface.co/ISTA-DASLab/Inkling-2-Mini-GSQ-RCO-GGUF/resolve/main/Inkling-2-Mini-GSQ-RCO-IQ3_S.gguf";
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
            # Requantizing attention to q5_k frees ~200 MiB VRAM on 6 GB RTX 2060 so long-context KV stays resident.
            "--attn-requant"
            "q5_k"
            "--loop-bf16"
            "--prompt-int8"
            "--vram-reserve-mib"
            "384"
            # Pin remaining ~6.0 GiB of experts in host RAM (~5.5 GiB RAM still free on 16 GB host).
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
            gpu = false;
            elastic = true;
            max_tokens = 512;
          }
          // lib.optionalAttrs (polyCfg.threads != null) {
            threads = polyCfg.threads;
          };
        }
      );

      startScript = pkgs.writeShellScript "llama-swap-start-polystrata-inkling-2-mini-iq3" ''
        set -euo pipefail
        port="$1"

        ${ls.mkEnsureFile {
          inherit pkgs lib;
          path = modelPath;
          url = modelUrl;
          label = "Inkling 2 Mini (ISTA-DASLab GSQ-RCO IQ3_S, 11.43 GB)";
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
        name = "PolyStrata · Inkling 2 Mini (GSQ-RCO IQ3_S)";
        description = "26.4B looped MoE (3 loops) · 11.43 GB GSQ-RCO (99.2% quality) · 128K q8_0 KV · CPU elastic vision";
        inherit aliases;
        useModelName = modelId;
        proxy = "http://127.0.0.1:\${PORT}";
        checkEndpoint = "/health";
        cmd = "${startScript} \${PORT}";
        metadata = {
          engine = "polystrata";
          quant = "GSQ-RCO-IQ3_S";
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
