{ inputs, ... }:
{
  flake.modules.nixos.managed-containers =
    { config, lib, ... }:
    let
      hasContainers = (lib.filterAttrs (_: c: c.enable) config.managedContainers) != { };
    in
    lib.mkIf hasContainers {
      environment = inputs.self.lib.mkIfPersistence config {
        persistence."/persistent".directories =
          [ "/var/lib/managed-containers" ]
          ++ lib.optional config.services.tor.enable "/var/lib/tor";
      };
    };
}
