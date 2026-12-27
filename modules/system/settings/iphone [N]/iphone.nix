# To see connected iphones
{
  flake.modules.nixos.iphone =
    { config, lib, pkgs, ... }:
    {
      services.usbmuxd = {
        enable = true;
        package = pkgs.usbmuxd2;
      };

      # usbmuxd2 initializes its Wi-Fi device manager via Avahi on startup; ensure
      # avahi-daemon is up first so spawnWIFIDeviceManager doesn't fail at boot.
      systemd.services = lib.mkIf config.services.avahi.enable {
        usbmuxd = {
          after = [ "avahi-daemon.service" ];
          wants = [ "avahi-daemon.service" ];
        };
      };

      services.gvfs.enable = true;

      environment.systemPackages = with pkgs; [
        libimobiledevice
        ifuse
      ];
    };
}