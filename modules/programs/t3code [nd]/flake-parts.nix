{ inputs, ... }:
{
  # NixOS/nixpkgs#589125 bumps t3code 0.1.8 -> 0.1.16 (Linux window capture
  # helpers, native module fixes, `t3code://` launcher, ...). nixos-unstable
  # still ships 0.1.8, so build the PR's package files on nixpkgs-unstable.
  #
  # The input follows `refs/pull/589125/head` rather than a commit, so
  # `nix flake update nixpkgs-t3code` picks up rebases and new pushes to the PR.
  # Once the PR reaches nixpkgs-unstable, drop this input and `mkPackage` and go
  # back to `pkgs.unstable.t3code`.
  flake-file.inputs.nixpkgs-t3code = {
    url = "github:NixOS/nixpkgs/pull/589125/head";
    flake = false;
  };

  flake.lib.t3code = {
    # Same package arguments as nixpkgs' own `t3code`; dependencies resolve from
    # nixpkgs-unstable (the snapshot the PR is written against) rather than the
    # host's stable nixpkgs.
    mkPackage =
      pkgs:
      (import inputs.nixpkgs-unstable {
        inherit (pkgs) config;
        system = pkgs.stdenv.hostPlatform.system;
      }).callPackage (inputs.nixpkgs-t3code + "/pkgs/by-name/t3/t3code/package.nix") { };
  };
}
