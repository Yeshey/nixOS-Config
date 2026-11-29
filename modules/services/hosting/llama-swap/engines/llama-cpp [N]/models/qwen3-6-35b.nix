# curl -N http://skyloft.tailb6874b.ts.net:9090/logs/stream/qwen3-6-35b-a3b
{ inputs, ... }:
{
  flake.modules.nixos.llama-swap-qwen-3-6 =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    let
      cacheDir = "/var/cache/llama-swap";
      hfHome = "${cacheDir}/huggingface";

      modelRepo = "unsloth/Qwen3.6-35B-A3B-GGUF";
      modelQuant = "UD-IQ3_XXS";

      cudaEnabled = inputs.self.lib.llamaSwap.hasCuda config lib;

      # Uses nixpkgs llama-cpp so CPU-only hosts (skyloft aarch64) avoid compiling mainline llama.cpp.
      llamaPackage =
        if cudaEnabled then
          pkgs.unstable.llama-cpp.override { cudaSupport = true; }
        else
          pkgs.unstable.llama-cpp;
    in
    {
      imports = [ inputs.self.modules.nixos.llama-swap ];

      services.llama-swap.settings.models."qwen3-6-35b-a3b" = {
        name = "llama.cpp · Qwen 3.6 35B-A3B (UD-IQ3_XXS)";
        description = "Qwen 3.6 35B-A3B MoE via HuggingFace cache";
        proxy = "http://127.0.0.1:\${PORT}";
        cmd = ''
          ${lib.getExe' llamaPackage "llama-server"} \
            -hf ${modelRepo}:${modelQuant} \
            --host 127.0.0.1 --port ''${PORT} \
            --no-webui \
            --fit-target 512 \
            --load-mode mmap \
            -c 32768 -np 1 \
            -ctk q8_0 -ctv q8_0 \
            --flash-attn on --jinja \
            -t 4
        '';
        ttl = 300;
        env = [
          "HF_HOME=${hfHome}"
          "LLAMA_CACHE=${hfHome}/hub"
        ];
        metadata = {
          engine = "llama-cpp";
          quant = modelQuant;
        };
      };

      systemd.services.llama-swap.environment.HF_HOME = hfHome;
    };
}
