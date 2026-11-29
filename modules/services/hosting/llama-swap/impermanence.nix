{ inputs, ... }:
{
  flake.modules.nixos.llama-swap = {
    key = "flake.modules.nixos.llama-swap:impermanence";
    imports = [
      (
        { config, ... }:
        {
          environment = inputs.self.lib.mkIfPersistence config {
            persistence."/persistent" = {
              directories = [
                {
                  directory = "/var/cache/llama-swap";
                  user = "llama-swap";
                  group = "llama-swap";
                  mode = "0750";
                }
                {
                  directory = "/var/lib/llama-swap";
                  user = "llama-swap";
                  group = "llama-swap";
                  mode = "0750";
                }
                {
                  directory = "/var/cache/llama-swap/huggingface";
                  user = "llama-swap";
                  group = "llama-swap";
                  mode = "0750";
                }
              ];
            };
          };
        }
      )
    ];
  };
}