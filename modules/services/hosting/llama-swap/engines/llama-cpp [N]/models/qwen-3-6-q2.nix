# curl -N http://skyloft.tailb6874b.ts.net:9090/logs/stream/qwen3-6-35b-a3b
{ inputs, ... }:
{
  flake.modules.nixos.llama-cpp-qwen-3-6-q2 =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    let
      ls = inputs.self.lib.llamaSwap;
      modelId = "llama-cpp/qwen3.6-35b-a3b-q2";
      modelQuant = "UD-Q2_K_XL";
      modelPath = "${ls.modelDir}/Qwen3.6-35B-A3B-${modelQuant}.gguf";
      # Unsloth Dynamic Q2_K_XL (12.29 GB / 11.45 GiB) — recommended floor for coding, math,
      # and agentic tool use. Direct GGUF download avoids -hf auto-fetching the 900 MB
      # mmproj-BF16 vision encoder on CPU and fits cleanly in skyloft's 23 GiB RAM.
      modelUrl = "https://huggingface.co/unsloth/Qwen3.6-35B-A3B-GGUF/resolve/main/Qwen3.6-35B-A3B-${modelQuant}.gguf";

      cudaEnabled = inputs.self.lib.llamaSwap.hasCuda config lib;

      # Uses prebuilt nixpkgs llama-cpp (with GGML_CPU_ALL_VARIANTS + ARMv8.2 DOTPROD)
      # so CPU-only hosts (skyloft aarch64) avoid compiling mainline llama.cpp.
      llamaPackage =
        if cudaEnabled then
          pkgs.unstable.llama-cpp.override { cudaSupport = true; }
        else
          pkgs.unstable.llama-cpp;

      startScript = pkgs.writeShellScript "llama-swap-start-llamacpp-qwen-3-6-q2" ''
        set -euo pipefail
        port="$1"

        ${ls.mkEnsureFile {
          inherit pkgs lib;
          path = modelPath;
          url = modelUrl;
          label = "Qwen 3.6 35B-A3B (${modelQuant}, 12.29 GB)";
        }}

        # Match physical core count (avoids SMT contention on x86; 4 cores on skyloft Neoverse-N1).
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
          --temp 0.6 --top-p 0.95 --top-k 20 --min-p 0.0 \
          -t "$phys_cores" -tb "$phys_cores"
      '';
    in
    {
      imports = [ inputs.self.modules.nixos.llama-swap ];

      services.llama-swap.settings.models.${modelId} = {
        name = "llama.cpp · Qwen 3.6 35B-A3B (${modelQuant})";
        description = "35B-A3B MoE · 12.29 GB coding/reasoning quant tuned for CPU-only skyloft";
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
