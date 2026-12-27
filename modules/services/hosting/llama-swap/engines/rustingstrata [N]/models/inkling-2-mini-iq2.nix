# Monitor live prefill/decode: curl -N http://hyrulecastle.tailb6874b.ts.net:9090/logs/stream/rustingstrata/inkling-2-mini-iq2
# Active model stats (JSON):   curl -s http://hyrulecastle.tailb6874b.ts.net:9090/upstream/rustingstrata/inkling-2-mini-iq2/api/stats | jq
# Unload / abort stuck job:    curl -s http://hyrulecastle.tailb6874b.ts.net:9090/unload
{ inputs, ... }:
{
  flake.modules.nixos.rustingstrata-inkling-2-mini-iq2 =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    let
      ls = inputs.self.lib.llamaSwap;
      modelId = "rustingstrata/inkling-2-mini-iq2";
      modelPath = "${ls.modelDir}/Inkling-2-Mini-UD-IQ2_XXS.gguf";
      # UD-IQ2_XXS (8.49 GB / 7.90 GiB) has zero MXFP4 tensors (unlike UD-Q2_K_XL which has 1 MXFP4
      # tensor unsupported by RustingStrata) and fits comfortably in 16 GB RAM + 6 GB VRAM.
      modelUrl = "https://huggingface.co/unsloth/Inkling-2-Mini-GGUF/resolve/main/Mainline_Support/Inkling-2-Mini-UD-IQ2_XXS.gguf_file";
      mmprojPath = "${ls.modelDir}/Inkling-2-Mini-mmproj-F16.gguf";
      mmprojUrl = "https://huggingface.co/unsloth/Inkling-2-Mini-GGUF/resolve/main/mmproj-F16.gguf";
      rustingstrataCfg = config.services.llama-swap-engines.rustingstrata;
      rustingstrataPkg = rustingstrataCfg.package;

      startScript = pkgs.writeShellScript "llama-swap-start-rustingstrata-inkling-2-mini-iq2" ''
        set -euo pipefail
        port="$1"

        ${ls.mkEnsureFile {
          inherit pkgs lib;
          path = modelPath;
          url = modelUrl;
          label = "Inkling 2 Mini (Mainline_Support UD-IQ2_XXS, 8.49 GB)";
        }}

        ${ls.mkEnsureFile {
          inherit pkgs lib;
          path = mmprojPath;
          url = mmprojUrl;
          label = "Inkling 2 Mini vision projector (mmproj-F16, 639 MB)";
        }}

        ${pkgs.coreutils}/bin/install -d -m 0700 /var/cache/llama-swap/rustingstrata/prompt-cache

        exec ${lib.getExe rustingstrataPkg} serve \
          --model ${lib.escapeShellArg modelPath} \
          --alias ${lib.escapeShellArg modelId} \
          --gpu \
          --addr "127.0.0.1:$port" \
          --ctx 32768 \
          --kv q4 \
          --vram-margin 384 \
          --ram-margin ${toString rustingstrataCfg.ramMargin} ${lib.optionalString (rustingstrataCfg.threads != null) "--threads ${toString rustingstrataCfg.threads} "}\
          --cache-ram 512 \
          --prompt-cache /var/cache/llama-swap/rustingstrata/prompt-cache/ \
          --mmproj ${lib.escapeShellArg mmprojPath} \
          --temp 1.0 --top-p 1.0 --top-k 0 --min-p 0.0
      '';
    in
    {
      imports = [ inputs.self.modules.nixos.llama-swap-rustingstrata ];

      services.llama-swap.settings.models.${modelId} = {
        name = "RustingStrata · Inkling 2 Mini (UD-IQ2_XXS)";
        description = "26.4B looped MoE (3 loops) · 8.49 GB quant · 32K q4 KV · tuned v1.4.5+ VRAM expert pool";
        proxy = "http://127.0.0.1:\${PORT}";
        checkEndpoint = "/health";
        cmd = "${startScript} \${PORT}";
        env = [
          # PR #138 per-expert VRAM pool: 32K ctx + 0.92 fraction + 1024 prefill tokens keeps ~1,076 experts in VRAM on 6 GB RTX 2060.
          "STRATA_DS_GPU_FRACTION=0.92,0.92"
          # PR #137 fast q4 KV decode kernels.
          "STRATA_DS_FAST_KERNELS=1"
          "STRATA_DS_PF_TOKENS=1024"
        ];
        metadata = {
          engine = "rustingstrata";
          quant = "UD-IQ2_XXS";
          loops = 3;
          context = 32768;
          vision = true;
        };
      }
      // lib.optionalAttrs (rustingstrataCfg.ttl != null) {
        ttl = rustingstrataCfg.ttl;
      };
    };
}
