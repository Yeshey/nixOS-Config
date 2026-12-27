{
  flake.modules.nixos.tuned =
    { lib, ... }:
    {
      # Upstream-maintained power daemon (TuneD + tuned-ppd).
      # Replaces power-profiles-daemon (GNOME / KDE Plasma) and disables
      # system76-power (COSMIC) automatically while exposing the standard
      # PowerProfiles D-Bus interface for desktop power sliders and
      # UPower-based AC/battery profile switching.
      services.upower.enable = lib.mkDefault true;

      services.tuned = {
        enable = true;
        ppdSupport = lib.mkDefault true;

        ppdSettings = {
          main = {
            default = lib.mkDefault "balanced";
            battery_detection = lib.mkDefault true;
          };
          profiles = {
            power-saver = lib.mkDefault "powersave";
            balanced = lib.mkDefault "balanced";
            performance = lib.mkDefault "throughput-performance";
          };
          battery = {
            balanced = lib.mkDefault "balanced-battery";
          };
        };
      };

      # Upstream tuned-ppd.service does not order itself after upower.service and
      # silently ignores DBusException during startup battery signaling setup.
      systemd.services.tuned-ppd = {
        after = [ "upower.service" ];
        wants = [ "upower.service" ];
      };
    };
}
