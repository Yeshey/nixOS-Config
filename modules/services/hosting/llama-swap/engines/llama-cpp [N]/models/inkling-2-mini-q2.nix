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
      modelPath = "${ls.modelDir}/Inkling-2-Mini-UD-Q2_K_XL.gguf";
      modelUrl = "https://huggingface.co/unsloth/Inkling-2-Mini-GGUF/resolve/main/Mainline_Support/Inkling-2-Mini-UD-Q2_K_XL.gguf_file";
      llamaPackage = config.services.llama-swap-engines.llama-cpp.package;

      startScript = pkgs.writeShellScript "llama-swap-start-llamacpp-inkling-2-mini-q2" ''
        set -euo pipefail
        port="$1"

        ${ls.mkEnsureFile {
          inherit pkgs lib;
          path = modelPath;
          url = modelUrl;
          label = "Inkling 2 Mini (Mainline_Support UD-Q2_K_XL, 9.14 GB)";
        }}

        exec ${lib.getExe' llamaPackage "llama-server"} \
          -m ${lib.escapeShellArg modelPath} \
          --alias ${lib.escapeShellArg modelId} \
          --host 127.0.0.1 --port "$port" \
          --no-webui --jinja \
          -fit off \
          -ngl 99 -cmoe \
          --moe-cache-mib 2800 --moe-cache-cpu-share 0.85 \
          -fa on --no-op-offload \
          -ctk q4_0 -ctv q4_0 \
          -c 32768 -ub 128 -np 2 \
          --temp 1.0 --top-p 1.0 --top-k 0 --min-p 0.0 \
          -t 6
      '';
    in
    {
      imports = [ inputs.self.modules.nixos.llama-swap-llama-cpp ];

      services.llama-swap.settings.models.${modelId} = {
        name = "llama.cpp · Inkling 2 Mini (UD-Q2_K_XL)";
        description = "26.4B looped MoE (3 loops) · 9.14 GB quant with 2800 MiB GPU MoE cache";
        proxy = "http://127.0.0.1:\${PORT}";
        checkEndpoint = "/health";
        cmd = "${startScript} \${PORT}";
        ttl = 300;
        metadata = {
          engine = "llama-cpp";
          quant = "UD-Q2_K_XL";
          loops = 3;
        };
      };
    };
}
