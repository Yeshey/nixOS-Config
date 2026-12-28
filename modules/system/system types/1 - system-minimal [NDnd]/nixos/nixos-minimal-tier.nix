{
  inputs,
  lib,
  ...
}:
{
  # default settings needed for all nixosConfigurations

  flake.modules.nixos.system-minimal-tier =
    { pkgs, ... }:
    {
      imports =[
        inputs.self.modules.nixos.pit-of-permittedInsecurePackages
      ];

      nixpkgs.overlays = [
        (final: _prev: {
          unstable = import inputs.nixpkgs-unstable {
            inherit (final) config;
            system = pkgs.stdenv.hostPlatform.system;
          };
        })
        (final: _prev: {
          unstable-small = import inputs.nixpkgs-unstable-small {
            inherit (final) config;
            system = pkgs.stdenv.hostPlatform.system;
          };
        })
        (final: prev: {
          nur = import inputs.nurpkgs {
            nurpkgs = prev;
            pkgs = prev;
          };
        })
      ];
      nixpkgs.config.allowUnfree = true;
      system.stateVersion = lib.mkDefault "26.11";

      nix.settings = {
        substituters = [
          # high priority since it's almost always used
          "https://cache.nixos.org?priority=10"
          "https://install.determinate.systems"
          "https://nix-community.cachix.org"
          "https://cache.nixos-cuda.org"
          "https://cache.numtide.com"
        ];

        trusted-public-keys = [
          "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="
          "cache.flakehub.com-3:hJuILl5sVK4iKm86JzgdXW12Y2Hwd5G07qKtHTOcDCM"
          "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
          "cache.nixos-cuda.org:74DUi4Ye579gUqzH4ziL9IyiJBlDpMRn9MBN8oNan9M="
          "niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g="
        ];

        experimental-features = [
          "nix-command"
          "flakes"
          "pipe-operators"
        ];

        # Improve resilience to crashes and interrupted power.
        fsync-store-paths = lib.mkDefault true;
        fsync-metadata = lib.mkDefault true;
        
        download-buffer-size = lib.mkDefault (1024 * 1024 * 1024);

        trusted-users = [
          "root"
          "@wheel"
        ];
      };

      nix.extraOptions = ''
        warn-dirty = false
        keep-outputs = true
      '';

      services.journald.settings.Journal = {
        SystemMaxUse = lib.mkDefault "250M";
        MaxRetentionSec = lib.mkDefault "14day";
      };

      systemd.coredump.settings.Coredump.MaxUse = lib.mkDefault "200M";

    };
}
