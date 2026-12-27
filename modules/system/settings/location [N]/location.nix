{
  flake.modules.nixos.location = {
    services.automatic-timezoned.enable = true;

    services.avahi.enable = true;

    # GNOME disables `services.geoclue2.enableDemoAgent`, which drops `geoclue-demo-agent`
    # from `[agent] whitelist` even though `automatic-timezoned-geoclue-agent` always runs it.
    services.geoclue2.whitelistedAgents = [
      "gnome-shell"
      "io.elementary.desktop.agent-geoclue2"
      "geoclue-demo-agent"
    ];
  };
}