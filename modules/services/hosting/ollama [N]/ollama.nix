{ inputs, ... }:
{
  flake.modules.nixos.ollama =
    { pkgs, config, ... }:
    {
      services.ollama = {
        package = pkgs.unstable.ollama;
        enable = true;
        openFirewall = true;
        host = "0.0.0.0";
        environmentVariables = {
          OLLAMA_ORIGINS = "*";
          OLLAMA_KEEP_ALIVE = "15m";
          OLLAMA_FLASH_ATTENTION = "1";
          OLLAMA_KV_CACHE_TYPE = "q8_0";
          OLLAMA_NUM_PARALLEL = "2";
          OLLAMA_CONTEXT_LENGTH = "65536";
          # OLLAMA_DEBUG = "1";
        };
      };
    };
}