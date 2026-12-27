# Monitor live prefill/decode: curl -N http://hyrulecastle.tailb6874b.ts.net:9090/logs/stream/polystrata/caveling-2-mini-abliterated-iq3
# Active model stats (JSON):   curl -s http://hyrulecastle.tailb6874b.ts.net:9090/upstream/polystrata/caveling-2-mini-abliterated-iq3/v1/status | jq
# Monitor Web UI (active):     http://hyrulecastle.tailb6874b.ts.net:9090/upstream/polystrata/caveling-2-mini-abliterated-iq3/
# Unload / abort stuck job:    curl -s http://hyrulecastle.tailb6874b.ts.net:9090/unload
{ inputs, ... }:
{
  flake.modules.nixos.polystrata-caveling-2-mini-abliterated-iq3 =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    let
      ls = inputs.self.lib.llamaSwap;
      polyCacheDir = inputs.self.lib.polystrata.cacheDir;
      modelId = "polystrata/caveling-2-mini-abliterated-iq3";
      aliases = [ "caveling-2-mini-abliterated" ];
      slug = "caveling-2-mini-abliterated-gsq-rco-iq3_s";
      stateDir = "${polyCacheDir}/${slug}";
      modelPath = "${ls.modelDir}/Inkling-2-Mini-Caveling-Abliterated-GSQ-RCO-IQ3_S-attnQ8_0.gguf";
      # caveman-so/caveling-2-mini (reasoning-trimmed) + nokeepai Unbound rank-1 abliteration grafted onto ISTA-DASLab GSQ-RCO IQ3_S (11.64 GB).
      modelUrl = "https://huggingface.co/jimbothigpen/Inkling-2-Mini-Caveling-Abliterated-GSQ-RCO-GGUF/resolve/main/Inkling-2-Mini-Caveling-Abliterated-GSQ-RCO-IQ3_S-attnQ8_0.gguf";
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
            # Pin remaining ~6.2 GiB of experts in host RAM (~5.3 GiB RAM still free on 16 GB host).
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
          # Recommended coding/agent sampling (temp=0.6, avoid greedy temp=0 and heavy penalties).
          # Use "stop" (not "recover", whose recovery prompt hardcodes Qwen <|im_start|> headers).
          reasoning_loop_recovery = "stop";
          sampling = {
            temperature = 0.6;
            top_p = 1.0;
            top_k = 0;
            min_p = 0.0;
            presence_penalty = 0.2;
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

      startScript = pkgs.writeShellScript "llama-swap-start-polystrata-caveling-2-mini-abliterated-iq3" ''
        set -euo pipefail
        port="$1"

        ${ls.mkEnsureFile {
          inherit pkgs lib;
          path = modelPath;
          url = modelUrl;
          label = "Caveling 2 Mini Abliterated (jimbothigpen GSQ-RCO IQ3_S-attnQ8_0, 11.64 GB)";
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
        name = "PolyStrata · Caveling 2 Mini Abliterated (GSQ-RCO IQ3_S)";
        description = "26.4B looped MoE (3 loops) · Caveling reasoning-trimmed + Unbound rank-1 abliterated · 11.64 GB GSQ-RCO · 128K q8_0 KV · CPU elastic vision";
        inherit aliases;
        useModelName = modelId;
        proxy = "http://127.0.0.1:\${PORT}";
        checkEndpoint = "/health";
        cmd = "${startScript} \${PORT}";
        metadata = {
          engine = "polystrata";
          quant = "GSQ-RCO-IQ3_S-attnQ8_0";
          variant = "caveling-abliterated";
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
