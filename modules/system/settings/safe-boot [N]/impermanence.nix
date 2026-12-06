{ inputs, ... }:
{
  flake.modules.nixos.safe-boot =
    { config, ... }:
    {
      environment = inputs.self.lib.mkIfPersistence config {
        persistence."/persistent" = {
          directories = [
            { directory = "/var/lib/sbctl"; mode = "0700"; }
          ];
        };
      };
    };
}
