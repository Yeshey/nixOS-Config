{
  flake.modules.nixos.zswap =
    { lib, ... }:
    {
      zramSwap.enable = false;

      boot.zswap = {
        enable = true;
        maxPoolPercent = lib.mkDefault 35;
      };
    };
}