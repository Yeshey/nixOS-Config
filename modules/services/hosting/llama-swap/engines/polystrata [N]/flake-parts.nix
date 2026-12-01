{ ... }:
{
  # Pinned to v0.2.20-poly.8 to stay in lockstep with the prebuilt CUDA 13 binary release in polystrata.nix.
  flake-file.inputs.polystrata = {
    url = "github:simplexai-labs/PolyStrata/v0.2.20-poly.8";
    flake = false;
  };
}
