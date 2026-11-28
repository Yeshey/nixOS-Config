{ inputs, ... }:
{
  flake.modules.nixos.strata =
    { config, ... }:
    {
      environment = inputs.self.lib.mkIfPersistence config {
        persistence."/persistent".directories = [
          {
            directory = "/var/lib/strata";
            user = "strata";
            group = "strata";
            mode = "0750";
          }
        ];
      };
    };
}
