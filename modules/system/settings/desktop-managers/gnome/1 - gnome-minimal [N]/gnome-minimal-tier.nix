{
  flake.modules.nixos.gnome-minimal-tier =
    { lib, pkgs, ... }:
    {
      systemConstants.isGnome = true;
      services.displayManager.gdm.enable = true;
      services.desktopManager.gnome.enable = true;
      programs.ssh.startAgent = lib.mkForce false;

      # Required by /etc/xdg/Xwayland-session.d/00-at-spi (launched by gsd-xsettings).
      environment.systemPackages = [ pkgs.xprop ];
    };

  flake.modules.homeManager.gnome-minimal-tier = { };
}