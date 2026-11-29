{
  inputs,
  ...
}:
{
  flake.modules.nixos.hyrulecastle = {
    imports = with inputs.self.modules.nixos; [
      system-desktop
      gnome-full
      # plasma-full
      # cosmic
      systemd-boot
      bluetooth
      tpm2
      btrfs
      nvidia
      tailscale

      yeshey-syncthing

      i2p
      waydroid
      ollama-cuda
      rustingstrata-qwen-3-6-q2 # (change to this one for coding) Prefill 94.18 tok/s Decode 16.01 tok/s
      rustingstrata-qwen-3-6-iq2 # Prefill 252.43 tok/s Decode 22.17 tok/s
      rustingstrata-inkling-2-mini-iq2 # Prefill 32.88 tok/s Decode 9.66 tok/s
      # rustingstrata-inkling-2-mini-iq3 # Prefill 9.57 tok/s Decode 6.89 tok/s
      # llama-cpp-inkling-2-mini-q2 Prefill 1.45 tok/s Decode 2.24 tok/s
      # llama-cpp-inkling-2-mini-iq3 Prefill 1.24 tok/s Decode 1.66 tok/s
      open-webui

      # hosting
      # speedtest-tracker
    ];
    home-manager.sharedModules = [
      inputs.self.modules.homeManager.hyrulecastle
    ];

    hardware.nvidia.prime.busIds = {
      intel = "PCI:0:2:0";
      nvidia = "PCI:1:0:0";
    };

    my-scripts = {
      enable = true;
      flakeLocation = "/home/yeshey/.setup";
      # hostName auto-detected from networking.hostName
    };

    boot.zswap.maxPoolPercent = 50;

    # networking.firewall.enable = false;

    networking.hostName = "hyrulecastle";
  };
  flake.modules.homeManager.hyrulecastle = { };
}
