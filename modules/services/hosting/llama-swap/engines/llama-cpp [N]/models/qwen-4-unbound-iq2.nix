# Monitor live prefill/decode: curl -N http://skyloft.tailb6874b.ts.net:9090/logs/stream/llama-cpp/qwen4-35b-a3b-unbound-iq2
# Unload / abort stuck job:    curl -s http://skyloft.tailb6874b.ts.net:9090/unload
{ inputs, ... }:
{
  flake.modules.nixos.llama-cpp-qwen-4-unbound-iq2 =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    let
      ls = inputs.self.lib.llamaSwap;
      modelId = "llama-cpp/qwen4-35b-a3b-unbound-iq2";
      aliases = [ "qwen4-35b-a3b-unbound" ];
      # nokeepai Qwen4-35B-A3B-Unbound v2.0 IQ2_M (2-shard imatrix GGUF, calibrated on 2,528 tensors):
      #   Shard 1 (13.04 GiB): dense + routed experts (256 experts, top-8) + embedded MTP
      #   Shard 2 (10.73 GiB): IQ4_NL per-layer n-gram embedding table (per_layer_token_embd.weight)
      # Tuned for CPU-only aarch64 skyloft (4x Neoverse-N1, 23 GiB RAM):
      #   --load-mode mmap --lazy-mode on streams shard 2 on demand (MADV_RANDOM, skips MAP_POPULATE)
      #   so shard 1 + q8_0 KV fit cleanly in RAM. Benchmarked faster than IQ2_M-Paired, i1-IQ2_XXS,
      #   q4_0/f16 KV, --repack 0, -dev none, and CPU speculative decoding (draft-mtp / ngram-cache).
      modelPath = "${ls.modelDir}/Qwen4-35B-A3B-Unbound-IQ2_M-00001-of-00002.gguf";
      modelUrl = "https://huggingface.co/nokeepai/Qwen4-35B-A3B-Unbound-GGUF/resolve/main/IQ2_M/Qwen4-35B-A3B-Unbound-IQ2_M-00001-of-00002.gguf";
      plePath = "${ls.modelDir}/Qwen4-35B-A3B-Unbound-IQ2_M-00002-of-00002.gguf";
      pleUrl = "https://huggingface.co/nokeepai/Qwen4-35B-A3B-Unbound-GGUF/resolve/main/IQ2_M/Qwen4-35B-A3B-Unbound-IQ2_M-00002-of-00002.gguf";

      cudaEnabled = inputs.self.lib.llamaSwap.hasCuda config lib;

      # Uses prebuilt nixpkgs llama-cpp (GGML_CPU_ALL_VARIANTS + ARMv8.2 DOTPROD + OpenBLAS)
      # so CPU-only hosts (skyloft aarch64) avoid compiling mainline llama.cpp.
      llamaPackage =
        if cudaEnabled then
          pkgs.unstable.llama-cpp.override { cudaSupport = true; }
        else
          pkgs.unstable.llama-cpp;

      startScript = pkgs.writeShellScript "llama-swap-start-llamacpp-qwen-4-unbound-iq2" ''
        set -euo pipefail
        port="$1"

        ${ls.mkEnsureFile {
          inherit pkgs lib;
          path = modelPath;
          url = modelUrl;
          label = "Qwen4-35B-A3B-Unbound v2.0 shard 1/2 (nokeepai IQ2_M weights, 13.04 GiB)";
        }}

        ${ls.mkEnsureFile {
          inherit pkgs lib;
          path = plePath;
          url = pleUrl;
          label = "Qwen4-35B-A3B-Unbound v2.0 shard 2/2 (IQ4_NL PLE n-gram table, 10.73 GiB)";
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
          --load-mode mmap --lazy-mode on ${lib.optionalString cudaEnabled "-ngl 99 -cmoe --no-op-offload -ot per_layer_token_embd=CPU"} \
          -c 163840 -np 1 \
          -cram 3072 -ctxcp 32 -cms 2048 \
          -b 2048 -ub 512 \
          -ctk q8_0 -ctv q8_0 \
          --flash-attn on \
          --poll 50 \
          --temp 0.7 --top-p 0.95 --top-k 20 --min-p 0.0 --repeat-penalty 1.0 \
          -t "$phys_cores" -tb "$phys_cores"
      '';
    in
    {
      imports = [ inputs.self.modules.nixos.llama-swap ];

      services.llama-swap.settings.models.${modelId} = {
        name = "llama.cpp · Qwen4 35B-A3B Unbound v2.0 (IQ2_M)";
        description = "35B-A3B MoE · Unbound v2.0 uncensored (13.04 GiB + 10.73 GiB lazy PLE) · 160K q8_0 KV · tuned for CPU-only skyloft";
        inherit aliases;
        useModelName = modelId;
        proxy = "http://127.0.0.1:\${PORT}";
        checkEndpoint = "/health";
        cmd = "${startScript} \${PORT}";
        metadata = {
          engine = "llama-cpp";
          quant = "IQ2_M";
          variant = "unbound-v2.0";
          context = 163840;
        };
      };
    };
}
