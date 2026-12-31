{
  inputs,
  ...
}:
{
  flake.modules.nixos.hyrulecastle = {
    imports = with inputs.self.modules.nixos; [
      system-desktop
      safe-boot
      anonymize
      gnome-full
      # plasma-full
      # cosmic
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
      #polystrata-inkling-2-mini-q2 # GSQ-RCO Q2_K_XL (128K, 98.0%): Cold pp2810 358.1 tok/s, Decode 30.1-32.9 tok/s
      polystrata-inkling-2-mini-iq3 # GSQ-RCO IQ3_S (128K, 99.2%): Cold pp2810 376.7 tok/s, Decode 24.9-32.7 tok/s
      polystrata-inkling-2-mini-unbound-iq3 # Unbound v3.1 GSQ-RCO IQ3_S (128K, uncensored + Prime anti-loop)
      polystrata-caveling-2-mini-abliterated-iq3 # Caveling Abliterated GSQ-RCO IQ3_S (128K, reasoning-trimmed + uncensored)
      # polystrata-qwen-4-iq2 # Unsloth UD-IQ2_XS (128K, --ple-direct + --ram-experts-mib 0): Cold pp2822 ~250 tok/s, Decode ~20-22 tok/s (short warm up to 36.6 tok/s)
      polystrata-qwen-4-unbound-iq3 # nokeepai Unbound v2.0 IQ3_XXS + Layer-39 H9/H12 anti-loop patch (128K, --basinkv-pool-mib 1452 quest/int8 4K hot, --leviathan T=1.0/0.95/20/pp 0.5, preserve_thinking=true, STRATA_BF16_TC=1, --ple-direct + --ram-experts-mib 5632 --pool-uncached)
      # polystrata-qwen-4-unbound-iq2 # Speed fallback: nokeepai Unbound v2.0 IQ2_M (128K, --basinkv-pool-mib 1452 quest/int8 4K hot)
      # rustingstrata-inkling-2-mini-q2 # GSQ-RCO Q2_K_XL (32K): Cold pp2810 177.9 tok/s, Decode 25.0-29.5 tok/s
      # rustingstrata-inkling-2-mini-iq2 # UD-IQ2_XXS (32K): Warm pp2048 228.3 tok/s, Decode 30.1-34.2 tok/s
      # rustingstrata-inkling-2-mini-iq3 # GSQ-RCO IQ3_S (32K): Cold pp2810 133.4 tok/s, Decode 18.5-20.0 tok/s
      # llama-cpp-inkling-2-mini-q2 # GSQ-RCO Q2_K_XL (11/12 loop GPU): Cold pp2048 266.6 tok/s, Decode 7.43 tok/s
      # llama-cpp-inkling-2-mini-iq3 # GSQ-RCO IQ3_S (10/12 loop GPU, --no-op-offload): Cold pp512 6.62 tok/s, Decode 5.38 tok/s
      open-webui

      # hosting
      t3code
      browser-egress-proxy
      hermes-personal-browser-client
      epic-free-games-client
      # speedtest-tracker
    ];
    home-manager.sharedModules = [
      inputs.self.modules.homeManager.hyrulecastle
    ];

    services.t3code.desktopClientMode = true;

    # Serve the fallback HTTP forwarding proxy on Tailscale for skyloft's Bot Screen
    # Chromium when the primary phone proxy (oneplus-13) is unreachable.
    services.browser-egress-proxy.enable = true;

    # Expose Brave's loopback CDP endpoint on the Tailscale IP for skyloft's Hermes browser tools.
    services.hermes-personal-browser-client = {
      enable = true;
      tailscaleBindAddress = "100.95.244.52";
      allowedTailscaleClients = [ "100.97.153.5" ]; # skyloft
    };

    # Advertise GNOME login / resume to skyloft and launch/release Brave on demand for Epic free games.
    services.epic-free-games-client = {
      enable = true;
      listenAddress = "100.95.244.52";
      allowedTailscaleClients = [ "100.97.153.5" ]; # skyloft
      serverTriggerHost = "100.97.153.5"; # skyloft
    };

    hardware.nvidia.prime.busIds = {
      intel = "PCI:0:2:0";
      nvidia = "PCI:1:0:0";
    };

    # Pin PolyStrata CPU experts & elastic vision to the 6 physical cores on i7-9750H
    # and compile CUDA kernels only for hyrulecastle's RTX 2060 Mobile (sm_75).
    services.llama-swap-engines.polystrata = {
      threads = 6;
      cudaArchitectures = [ "75-real" ];
    };

    my-scripts = {
      enable = true;
      flakeLocation = "/home/yeshey/.setup";
      # hostName auto-detected from networking.hostName
    };

    # Cap zswap pool at 25% (~3.9 GiB max on 16 GiB RAM) so compressed swap cannot crowd
    # out active desktop or Qwen4 working sets (50% let zswap claim half of RAM under pressure).
    boot.zswap.maxPoolPercent = 25;

    # Leave user-.slice swap uncapped on hyrulecastle: normal Floorp/Chromium/Codium desktop
    # sessions hold 8-15 GiB of cold tabs in swap so Qwen4 can claim full RAM (even if left
    # logged in before suspend/WoL); systemd-oomd (user.slice 60%/30s) kills runaway leaks.
    # Leave RAM uncapped on llama-swap so WoL/logged-out Qwen4 sessions can use all available
    # RAM up to 256K + vision without throttling, while capping swap at 3G so it stays within
    # fast zswap and never thrashes the 58.5 GiB SATA QLC swap partition.
    systemd.services.llama-swap.serviceConfig = {
      MemorySwapMax = "3G";
    };

    boot.loader.limine.extraEntries = ''
      /Windows
        protocol: efi_boot_entry
        entry: Windows Boot Manager
    '';

    # Ignore laptop lid-close events everywhere (logged in, at the GDM login screen,
    # on battery/AC, or after waking via WoL with the lid closed) so hyrulecastle stays
    # awake instead of suspending when the lid is shut.
    services.logind.settings.Login = {
      HandleLidSwitch = "ignore";
      HandleLidSwitchExternalPower = "ignore";
      HandleLidSwitchDocked = "ignore";
    };

    # networking.firewall.enable = false;

    networking.hostName = "hyrulecastle";
  };
  flake.modules.homeManager.hyrulecastle = { };
}
