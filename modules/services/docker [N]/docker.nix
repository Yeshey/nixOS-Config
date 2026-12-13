{
  flake.modules.nixos.docker = { lib, ... }: {
    virtualisation.docker = {
      enable = true;
      autoPrune = {
        enable = lib.mkDefault true;
        flags = lib.mkDefault [ "--all" ];
      };
    };
  };
}