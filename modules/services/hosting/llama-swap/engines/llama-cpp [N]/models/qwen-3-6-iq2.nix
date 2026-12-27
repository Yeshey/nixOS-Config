# curl -N http://skyloft.tailb6874b.ts.net:9090/logs/stream/qwen3-6-35b-a3b
{ inputs, ... }:
{
  flake.modules.nixos.llama-cpp-qwen-3-6-iq2 =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    let
      ls = inputs.self.lib.llamaSwap;
      modelId = "llama-cpp/qwen3.6-35b-a3b-iq2";
      modelQuant = "UD-IQ2_XXS";
      modelPath = "${ls.modelDir}/Qwen3.6-35B-A3B-${modelQuant}.gguf";
      # Compact UD-IQ2_XXS (10.76 GB / 10.02 GiB) — faster CPU decode for casual chat/Q&A
      # on skyloft. Switch to llama-cpp-qwen-3-6-q2 for coding, math, or agentic tool use.
      modelUrl = "https://huggingface.co/unsloth/Qwen3.6-35B-A3B-GGUF/resolve/main/Qwen3.6-35B-A3B-${modelQuant}.gguf";

      cudaEnabled = inputs.self.lib.llamaSwap.hasCuda config lib;

      llamaPackage =
        if cudaEnabled then
          pkgs.unstable.llama-cpp.override { cudaSupport = true; }
        else
          pkgs.unstable.llama-cpp;

      startScript = pkgs.writeShellScript "llama-swap-start-llamacpp-qwen-3-6-iq2" ''
        set -euo pipefail
        port="$1"

        ${ls.mkEnsureFile {
          inherit pkgs lib;
          path = modelPath;
          url = modelUrl;
          label = "Qwen 3.6 35B-A3B (${modelQuant}, 10.76 GB)";
        }}

        phys_cores="$(${pkgs.util-linux}/bin/lscpu -p=CORE | ${pkgs.gnugrep}/bin/grep -v '^#' | ${pkgs.coreutils}/bin/sort -u | ${pkgs.coreutils}/bin/wc -l)"
        if [ -z "$phys_cores" ] || [ "$phys_cores" -lt 1 ]; then
          phys_cores=4
        fi

        exec ${lib.getExe' llamaPackage "llama-server"} \
          -m ${lib.escapeShellArg modelPath} \
          --alias ${lib.escapeShellArg modelId} \
          --host 127.0.0.1 --port "$port" \
          --no-webui --jinja \
          --no-mmproj \
          -fit off --no-warmup \
          --load-mode mmap ${lib.optionalString cudaEnabled "-ngl 99 -cmoe --no-op-offload"} \
          -c 262144 -np 2 \
          -cram 3072 -ctxcp 32 -cms 2048 \
          -b 2048 -ub 512 \
          -ctk q4_0 -ctv q4_0 \
          --flash-attn on \
          --temp 0.7 --top-p 0.8 --top-k 20 --min-p 0.0 --presence-penalty 1.5 \
          -t "$phys_cores" -tb "$phys_cores"
      '';
    in
    {
      imports = [ inputs.self.modules.nixos.llama-swap ];

      services.llama-swap.settings.models.${modelId} = {
        name = "llama.cpp · Qwen 3.6 35B-A3B (${modelQuant})";
        description = "35B-A3B MoE · 10.76 GB compact chat quant tuned for CPU-only skyloft";
        aliases = [ "qwen3-6-35b-a3b" ];
        proxy = "http://127.0.0.1:\${PORT}";
        checkEndpoint = "/health";
        cmd = "${startScript} \${PORT}";
        metadata = {
          engine = "llama-cpp";
          quant = modelQuant;
        };
      };
    };
}
