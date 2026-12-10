{ inputs, ... }:
{
  flake.modules.nixos.owntracks =
    { config, ... }:
    {
      environment = inputs.self.lib.mkIfPersistence config {
        persistence."/persistent".directories = [
          {
            directory = "/var/lib/owntracks";
            user = "owntracks";
            group = "owntracks";
            mode = "0750";
          }
        ];
      };
    };
}
