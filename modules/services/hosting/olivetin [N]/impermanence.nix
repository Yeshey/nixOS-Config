{ inputs, ... }:
{
  flake.modules.nixos.olivetin =
    { config, ... }:
    {
      environment = inputs.self.lib.mkIfPersistence config {
        persistence."/persistent".directories = [
          {
            directory = "/var/lib/olivetin";
            user = "olivetin";
            group = "olivetin";
            mode = "0750";
          }
        ];
      };
    };
}
