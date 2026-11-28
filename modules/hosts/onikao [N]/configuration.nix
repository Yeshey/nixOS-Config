{
  inputs,
  ...
}:
{
  flake.modules.nixos.onikao = 
  { pkgs, ... }:
  {
    imports = with inputs.self.modules.nixos; [
      system-cli
      plasma-minimal
      tailscale
      # hosting
      # speedtest-tracker
      # code-server
      xrdp
      firefox
      vscodium
      llama-swap-inkling-mini
      # strata
      # jupyter
      # ollama
    ];
    # AMD box: do not inherit the 6 GB NVIDIA expert pin. Unverified starting point.
    custom.inklingMini.args = "-ngl 99 -c 32768";
    home-manager.sharedModules = [
      inputs.self.modules.homeManager.onikao
    ];
    nixpkgs.config.allowUnsupportedSystem = true;
    nixpkgs.config.allowBroken = true;

    environment.systemPackages = with pkgs; [
      github-desktop
      unstable.amdtop
    ];

    my-scripts = {
      enable = true;
      flakeLocation = "/home/yeshey/.setup";
    };

    services.openssh = {
      enable = true;
      settings.PasswordAuthentication = false;
      settings.KbdInteractiveAuthentication = false;
      settings.PermitRootLogin = "prohibit-password";
      settings.PerSourcePenalties = "no"; # sometimes killed reverse proxy tunnels
    };

    networking.hostName = "onikao"; 
  };
  flake.modules.homeManager.onikao = { };
}
