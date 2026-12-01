{ inputs, ... }:
{
  flake.modules.homeManager.t3code-desktop = {
    key = "flake.modules.homeManager.t3code-desktop:impermanence";
    imports = [
      (
        { config, ... }:
        {
          home = inputs.self.lib.mkIfPersistence config {
            persistence."/persistent".directories = [
              ".t3"
            ];
          };
        }
      )
    ];
  };
}
