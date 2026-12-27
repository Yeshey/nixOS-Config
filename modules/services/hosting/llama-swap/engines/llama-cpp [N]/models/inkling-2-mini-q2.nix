# Monitor live prefill/decode: curl -N http://hyrulecastle.tailb6874b.ts.net:9090/logs/stream/llama-cpp/inkling-2-mini-q2
# Unload / abort stuck job:    curl -s http://hyrulecastle.tailb6874b.ts.net:9090/unload
{ inputs, ... }:
{
  flake.modules.nixos.llama-cpp-inkling-2-mini-q2 =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    let
      ls = inputs.self.lib.llamaSwap;
      modelId = "llama-cpp/inkling-2-mini-q2";
      modelPath = "${ls.modelDir}/Inkling-2-Mini-GSQ-RCO-Q2_K_XL.gguf";
      modelUrl = "https://huggingface.co/ISTA-DASLab/Inkling-2-Mini-GSQ-RCO-GGUF/resolve/main/Inkling-2-Mini-GSQ-RCO-Q2_K_XL.gguf";
      mmprojPath = "${ls.modelDir}/Inkling-2-Mini-mmproj-F16.gguf";
      mmprojUrl = "https://huggingface.co/unsloth/Inkling-2-Mini-GGUF/resolve/main/mmproj-F16.gguf";
      llamaPackage = config.services.llama-swap-engines.llama-cpp.package;

      startScript = pkgs.writeShellScript "llama-swap-start-llamacpp-inkling-2-mini-q2" ''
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

        # Keep 11/12 3x-looped middle blocks (6-15, 17) on 6 GB GPU and offload outer blocks (0-5, 18-23) + blk.16 to CPU.
        # Keep op-offload ON (default): --no-op-offload drops prefill 25x on 6-core CPUs.
        exec ${lib.getExe' llamaPackage "llama-server"} \
          -m ${lib.escapeShellArg modelPath} \
          --mmproj ${lib.escapeShellArg mmprojPath} \
          --no-mmproj-offload \
          --alias ${lib.escapeShellArg modelId} \
          --host 127.0.0.1 --port "$port" \
          --no-webui --jinja \
          -fit off \
          -ngl 99 \
          -ot 'blk.(0|1|2|3|4|5|16|18|19|20|21|22|23).ffn_.*_exps=CPU' \
          -fa on \
          -ctk q4_0 -ctv q4_0 \
          -c 32768 -b 512 -ub 256 -np 1 \
          -cram 1024 -ctxcp 32 -cms 2048 \
          --temp 1.0 --top-p 1.0 --top-k 0 --min-p 0.0 \
          -t 6
      '';
    in
    {
      imports = [ inputs.self.modules.nixos.llama-swap-llama-cpp ];

      services.llama-swap.settings.models.${modelId} = {
        name = "llama.cpp · Inkling 2 Mini (GSQ-RCO Q2_K_XL)";
        description = "26.4B looped MoE (3 loops) · 9.79 GB GSQ-RCO · 11/12 looped blocks on GPU";
        proxy = "http://127.0.0.1:\${PORT}";
        checkEndpoint = "/health";
        cmd = "${startScript} \${PORT}";
        metadata = {
          engine = "llama-cpp";
          quant = "GSQ-RCO-Q2_K_XL";
          loops = 3;
          context = 32768;
          vision = true;
        };
      };
    };
}
