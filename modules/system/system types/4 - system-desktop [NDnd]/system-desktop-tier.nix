{
  inputs,
  ...
}:
{
  # expansion of cli system for desktop use

  flake.modules.nixos.system-desktop-tier = { pkgs, lib, ... }: {
    imports = with inputs.self.modules.nixos; [
      system-cli-tier

      upgrade-on-shutdown
      flatpak
      printing
      virt
      steam
      iphone
      appimage
      desktop-apps
      tuned
    ];

    virtualisation.docker.enableOnBoot = lib.mkDefault false;
    programs.gphoto2.enable = true; # to be able to access digital cameras
    networking.resolvconf.dnsExtensionMechanism = lib.mkDefault false; # https://github.com/NixOS/nixpkgs/issues/24433
    services.automatic-timezoned.enable = true;
    networking.networkmanager = {
      enable = true;
      plugins = [
        pkgs.networkmanager-openvpn
      ];
    };
    systemd.services.dhcpcd.enable = false; # Can cause conflict with network manager. For example, eduroam in ISCTE.

    # Enable user-slice OOM protection on desktops (kills runaway apps / orphaned SSH scopes
    # at 60% sustained memory pressure) while protecting the core desktop session.
    systemd.oomd.enableUserSlices = lib.mkDefault true;

    # Soft RAM protection (cgroup v2 MemoryLow is hierarchical, so every ancestor down to
    # the user's session.slice must carry it). Only protects what session.slice actually uses
    # (typically ~0.5-1.5 GiB for GNOME/Wayland/PipeWire/D-Bus), leaving app.slice unprotected
    # so browsers/apps reclaim first. Costs 0 B when nobody is logged in (e.g. WoL server mode).
    systemd.slices."user".sliceConfig.MemoryLow = lib.mkDefault "2G";
    systemd.slices."user-" = {
      # MUST use asDropin so systemd installs /etc/systemd/system/user-.slice.d/ (prefix drop-in);
      # a standalone user-.slice file is silently ignored by user-<UID>.slice.
      overrideStrategy = lib.mkDefault "asDropin";
      sliceConfig.MemoryLow = lib.mkDefault "2G";
    };
    systemd.services."user@".serviceConfig.MemoryLow = lib.mkDefault "2G";
    systemd.user.slices."session".sliceConfig = {
      MemoryLow = lib.mkDefault "2G";
      ManagedOOMPreference = lib.mkDefault "avoid";
    };
  };

  flake.modules.darwin.system-desktop = {
    imports = with inputs.self.modules.darwin; [
      system-cli
    ];
  };

  flake.modules.homeManager.system-desktop-tier = {
    imports = with inputs.self.modules.homeManager; [
      system-cli-tier

      desktop-apps
      desktop-apps-flatpak
      t3code-desktop
      firefox
      vscodium
      zed-editor
    ];
  };
}
