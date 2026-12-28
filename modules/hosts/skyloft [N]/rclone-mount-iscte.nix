{ inputs, ... }:
{
  flake.modules.nixos.skyloft =
    {
      imports = with inputs.self.modules.nixos; [ rclone-mount-onedrive ];

      rclone-mount-onedrive = {
        OneDriveISCTE = {
          enable     = true;
          remote     = "OneDriveISCTE:";
          mountPoint = "/mnt/OneDrive/ISCTE";
          allowOther = true;
        };
      };
      # programs.fuse.userAllowOther is now set automatically by the module
      # when any mount has allowOther = true, so you can drop that line.
      # Do not order home-manager-yeshey after remote-fs.target: skyloft disables
      # xdg.userDirs.createDirectories so HM activation never touches FUSE and can
      # start user services (t3code, sops-nix) even if OneDrive is offline.
    };
}