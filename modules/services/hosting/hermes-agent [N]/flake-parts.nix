{ ... }:
{
  # Track upstream Hermes Agent directly so `nix flake update` pulls updates automatically.
  flake-file.inputs.hermes-agent.url = "github:NousResearch/hermes-agent";
}
