{ ... }:
{
  # Track upstream Hermes Agent directly so `nix flake update` pulls updates automatically.
  flake-file.inputs.hermes-agent.url = "github:NousResearch/hermes-agent";
  # Packages `anomalyco/browse` as `opencode-browse` (prebuilt on cache.numtide.com).
  flake-file.inputs.llm-agents.url = "github:numtide/llm-agents.nix";
}
