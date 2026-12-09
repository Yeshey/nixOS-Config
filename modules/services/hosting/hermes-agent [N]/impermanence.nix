{ inputs, ... }:
{
  flake.modules.nixos.hermes-agent =
    { config, ... }:
    {
      # Persists Hermes state when running bare-metal; inside a managedContainer,
      # the host persists /var/lib/managed-containers/<name>/persist instead.
      environment = inputs.self.lib.mkIfPersistence config {
        persistence."/persistent".directories = [ config.services.hermes-agent.stateDir ];
      };
    };
}
