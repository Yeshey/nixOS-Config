# Monitor live prefill/decode: curl -N http://hyrulecastle.tailb6874b.ts.net:9090/logs/stream/rustingstrata/qwen3.6-35b-a3b-iq2
# Active model stats (JSON):   curl -s http://hyrulecastle.tailb6874b.ts.net:9090/upstream/rustingstrata/qwen3.6-35b-a3b-iq2/api/stats | jq
# Unload / abort stuck job:    curl -s http://hyrulecastle.tailb6874b.ts.net:9090/unload
{ inputs, ... }:
{
  flake.modules.nixos.rustingstrata-qwen-3-6-iq2 =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    let
      ls = inputs.self.lib.llamaSwap;
      modelId = "rustingstrata/qwen3.6-35b-a3b-iq2";
      modelPath = "${ls.modelDir}/Qwen3.6-35B-A3B-UD-IQ2_XXS.gguf";
      # Compact UD-IQ2_XXS (10.76 GB / 10.02 GiB) — 1.81 GB smaller than MTP UD-Q2_K_XL
      # for tighter 16 GB RAM hosts where keeping all cold experts in page cache matters.
      modelUrl = "https://huggingface.co/unsloth/Qwen3.6-35B-A3B-GGUF/resolve/main/Qwen3.6-35B-A3B-UD-IQ2_XXS.gguf";
      rustingstrataCfg = config.services.llama-swap-engines.rustingstrata;
      rustingstrataPkg = rustingstrataCfg.package;

      startScript = pkgs.writeShellScript "llama-swap-start-rustingstrata-qwen-3-6-iq2" ''
        set -euo pipefail
        port="$1"

        ${ls.mkEnsureFile {
          inherit pkgs lib;
          path = modelPath;
          url = modelUrl;
          label = "Qwen 3.6 35B-A3B (UD-IQ2_XXS, 10.76 GB)";
        }}

        ${pkgs.coreutils}/bin/install -d -m 0700 /var/cache/llama-swap/rustingstrata/prompt-cache

        exec ${lib.getExe rustingstrataPkg} serve \
          --model ${lib.escapeShellArg modelPath} \
          --alias ${lib.escapeShellArg modelId} \
          --gpu \
          --addr "127.0.0.1:$port" \
          --ctx 98304 \
          --parallel 2 \
          --kv turbo4 \
          --vram-margin 384 \
          --ram-margin ${toString rustingstrataCfg.ramMargin} ${lib.optionalString (rustingstrataCfg.threads != null) "--threads ${toString rustingstrataCfg.threads} "}\
          --cache-ram 1024 \
          --prompt-cache /var/cache/llama-swap/rustingstrata/prompt-cache/ \
          --mmproj none \
          --temp 0.6 --top-p 0.95 --top-k 20 --min-p 0.0
      '';
    in
    {
      imports = [ inputs.self.modules.nixos.llama-swap-rustingstrata ];

      services.llama-swap.settings.models.${modelId} = {
        name = "RustingStrata · Qwen 3.6 35B-A3B (UD-IQ2_XXS)";
        description = "35B-A3B MoE · 10.76 GB compact quant with TurboQuant 4-bit KV for 16 GB RAM + 6 GB VRAM";
        proxy = "http://127.0.0.1:\${PORT}";
        checkEndpoint = "/health";
        cmd = "${startScript} \${PORT}";
        metadata = {
          engine = "rustingstrata";
          quant = "UD-IQ2_XXS";
          mtp = false;
        };
      }
      // lib.optionalAttrs (rustingstrataCfg.ttl != null) {
        ttl = rustingstrataCfg.ttl;
      };
    };
}
