{
  inputs,
  ...
}:
let
  username = "yeshey";
  myStoragePath = "/mnt/OneDrive/ISCTE";
in
{
  flake.modules.nixos.skyloft =
    { lib, ... }:
    {
      imports = [
        inputs.self.modules.nixos.${username}
      ];
      options.yeshey.dataStoragePath = lib.mkOption { type = lib.types.str; };
      config = {
        yeshey.dataStoragePath = myStoragePath;
        home-manager.users."${username}" = {
          "${username}".dataStoragePath = myStoragePath;
          # Avoid touching FUSE-mounted /mnt/OneDrive/ISCTE during Home Manager
          # activation: if OneDrive is unreachable at boot, mkdir blocks in D-state
          # and times out home-manager-yeshey.service (preventing t3code/sops-nix).
          xdg.userDirs.createDirectories = false;
        };
      };
    };
}


