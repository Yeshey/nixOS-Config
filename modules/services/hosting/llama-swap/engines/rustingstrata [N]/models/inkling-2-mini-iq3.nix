# Monitor live prefill/decode: curl -N http://hyrulecastle.tailb6874b.ts.net:9090/logs/stream/rustingstrata/inkling-2-mini-iq3
# Active model stats (JSON):   curl -s http://hyrulecastle.tailb6874b.ts.net:9090/upstream/rustingstrata/inkling-2-mini-iq3/api/stats | jq
# Unload / abort stuck job:    curl -s http://hyrulecastle.tailb6874b.ts.net:9090/unload
{ inputs, ... }:
{
  flake.modules.nixos.rustingstrata-inkling-2-mini-iq3 =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    let
      ls = inputs.self.lib.llamaSwap;
      modelId = "rustingstrata/inkling-2-mini-iq3";
      modelPath = "${ls.modelDir}/Inkling-2-Mini-UD-IQ3_XXS.gguf";
      modelUrl = "https://huggingface.co/unsloth/Inkling-2-Mini-GGUF/resolve/main/Mainline_Support/Inkling-2-Mini-UD-IQ3_XXS.gguf_file";
      mmprojPath = "${ls.modelDir}/Inkling-2-Mini-mmproj-F16.gguf";
      mmprojUrl = "https://huggingface.co/unsloth/Inkling-2-Mini-GGUF/resolve/main/mmproj-F16.gguf";
      rustingstrataCfg = config.services.llama-swap-engines.rustingstrata;
      rustingstrataPkg = rustingstrataCfg.package;

      startScript = pkgs.writeShellScript "llama-swap-start-rustingstrata-inkling-2-mini-iq3" ''
        set -euo pipefail
        port="$1"

        ${ls.mkEnsureFile {
          inherit pkgs lib;
          path = modelPath;
          url = modelUrl;
          label = "Inkling 2 Mini (Mainline_Support UD-IQ3_XXS, 11.66 GB)";
        }}

        ${ls.mkEnsureFile {
          inherit pkgs lib;
          path = mmprojPath;
          url = mmprojUrl;
          label = "Inkling 2 Mini vision projector (mmproj-F16, 639 MB)";
        }}

        exec ${lib.getExe rustingstrataPkg} serve \
          --model ${lib.escapeShellArg modelPath} \
          --alias ${lib.escapeShellArg modelId} \
          --gpu \
          --addr "127.0.0.1:$port" \
          --ctx 131072 \
          --kv q4 \
          --vram-margin 384 \
          --ram-margin ${toString rustingstrataCfg.ramMargin} ${lib.optionalString (rustingstrataCfg.threads != null) "--threads ${toString rustingstrataCfg.threads} "}\
          --cache-ram 0 \
          --mmproj ${lib.escapeShellArg mmprojPath} \
          --temp 1.0 --top-p 1.0 --top-k 0 --min-p 0.0
      '';
    in
    {
      imports = [ inputs.self.modules.nixos.llama-swap-rustingstrata ];

      services.llama-swap.settings.models.${modelId} = {
        name = "RustingStrata · Inkling 2 Mini (UD-IQ3_XXS)";
        description = "26.4B looped MoE (3 loops) · 11.66 GB higher-quality quant";
        aliases = [ "inkling-2-mini" ];
        proxy = "http://127.0.0.1:\${PORT}";
        checkEndpoint = "/health";
        cmd = "${startScript} \${PORT}";
        env = [
          "STRATA_DS_GPU_FRACTION=0.75,0.9"
        ];
        metadata = {
          engine = "rustingstrata";
          quant = "UD-IQ3_XXS";
          loops = 3;
          vision = true;
        };
      }
      // lib.optionalAttrs (rustingstrataCfg.ttl != null) {
        ttl = rustingstrataCfg.ttl;
      };
    };
}
