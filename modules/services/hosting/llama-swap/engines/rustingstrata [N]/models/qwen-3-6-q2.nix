# Monitor live prefill/decode: curl -N http://hyrulecastle.tailb6874b.ts.net:9090/logs/stream/rustingstrata/qwen3.6-35b-a3b-q2
# Active model stats (JSON):   curl -s http://hyrulecastle.tailb6874b.ts.net:9090/upstream/rustingstrata/qwen3.6-35b-a3b-q2/api/stats | jq
# Unload / abort stuck job:    curl -s http://hyrulecastle.tailb6874b.ts.net:9090/unload
{ inputs, ... }:
{
  flake.modules.nixos.rustingstrata-qwen-3-6-q2 =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    let
      ls = inputs.self.lib.llamaSwap;
      modelId = "rustingstrata/qwen3.6-35b-a3b-q2";
      modelPath = "${ls.modelDir}/Qwen3.6-35B-A3B-MTP-UD-Q2_K_XL.gguf";
      # Unsloth Dynamic Q2_K_XL with embedded MTP draft head (12.57 GB / 11.71 GiB).
      # Zero unsupported quant types; RustingStrata keeps hot experts in VRAM and uses
      # TurboQuant 4-bit KV (~540 MB per 96K slot × 2 slots = ~1.08 GB on 10 attention layers).
      # Note: --parallel > 1 disables --mtp drafting; switch back to --mtp 1 for max single-stream speed.
      modelUrl = "https://huggingface.co/unsloth/Qwen3.6-35B-A3B-MTP-GGUF/resolve/main/Qwen3.6-35B-A3B-UD-Q2_K_XL.gguf";
      rustingstrataCfg = config.services.llama-swap-engines.rustingstrata;
      rustingstrataPkg = rustingstrataCfg.package;

      startScript = pkgs.writeShellScript "llama-swap-start-rustingstrata-qwen-3-6-q2" ''
        set -euo pipefail
        port="$1"

        ${ls.mkEnsureFile {
          inherit pkgs lib;
          path = modelPath;
          url = modelUrl;
          label = "Qwen 3.6 35B-A3B (MTP UD-Q2_K_XL, 12.57 GB)";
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
        name = "RustingStrata · Qwen 3.6 35B-A3B (MTP UD-Q2_K_XL)";
        description = "35B-A3B MoE · 12.57 GB MTP quant with TurboQuant 4-bit KV + GPU expert offload";
        aliases = [ "qwen3-6-35b-a3b" ];
        proxy = "http://127.0.0.1:\${PORT}";
        checkEndpoint = "/health";
        cmd = "${startScript} \${PORT}";
        metadata = {
          engine = "rustingstrata";
          quant = "UD-Q2_K_XL";
          mtp = true;
        };
      }
      // lib.optionalAttrs (rustingstrataCfg.ttl != null) {
        ttl = rustingstrataCfg.ttl;
      };
    };
}
