{ inputs, ... }:
{
  flake.modules.nixos.hyrulecastle =
    { config, lib, pkgs, modulesPath, ... }:
    let
      hdaJackRetaskFwContent = ''
        [codec]
        0x10ec0257 0x17aa3810 0

        [pincfg]
        0x12 0x90a60120
        0x13 0x40000000
        0x14 0x90170110
        0x18 0x411111f0
        0x19 0x90a60160
        0x1a 0x411111f0
        0x1b 0x411111f0
        0x1d 0x40661b45
        0x1e 0x411111f0
        0x21 0x0421101f
      '';
      hdaJackRetaskFwPkg = pkgs.runCommand "hda-jack-retask-custom-fw" { } ''
        mkdir -p $out/lib/firmware
        echo "${hdaJackRetaskFwContent}" > $out/lib/firmware/hda-jack-retask.fw
      '';
    in
    {
      imports = [
        (modulesPath + "/installer/scan/not-detected.nix")
        inputs.nixos-hardware.nixosModules.common-cpu-intel
        inputs.nixos-hardware.nixosModules.common-pc-ssd
      ];

      boot.initrd.availableKernelModules = [ "xhci_pci" "ahci" "nvme" "usbhid" "usb_storage" "sd_mod" ];
      boot.initrd.kernelModules = [ ];
      boot.kernelModules = [ "kvm-intel" ];
      boot.extraModulePackages = [ ];
      boot.kernelParams = [ "i915.force_probe=46a6" ];

      swapDevices = [{
        device = "/dev/disk/by-label/DataDiskSwap";
        priority = 2;
        options = [ "nofail" ];
      }];

      nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";
      hardware.cpu.intel.updateMicrocode = lib.mkDefault config.hardware.enableRedistributableFirmware;

      hardware.firmware = [ hdaJackRetaskFwPkg ];
      boot.extraModprobeConfig = ''
        options snd-hda-intel patch=hda-jack-retask.fw
        # Point NVIDIA VRAM preservation (NVreg_PreserveVideoMemoryAllocations=1) to a
        # dedicated Btrfs NOCOW (+C) directory instead of /tmp (mounted with compress-force=zstd:3),
        # preventing CoW/zstd writeback stalls that trip the 20s kernel suspend freezer timeout.
        options nvidia NVreg_TemporaryFilePath=/var/tmp/nvidia-suspend
      '';

      # Create the NVIDIA suspend VRAM backing directory with Btrfs +C (NOCOW, which also
      # disables compress-force=zstd:3) on every boot.
      systemd.tmpfiles.rules = [
        "d /var/tmp/nvidia-suspend 0755 root root -"
        "h /var/tmp/nvidia-suspend - - - - +C"
      ];

      # Force S3 (mem/deep) only and disable systemd's fallback to s2idle (freeze),
      # which fails on this 9th-gen PCH (thermal S0ix abort) and does not match CNVW S3 WoWLAN.
      # Also block all hibernation modes globally so nothing (UPower, desktop power managers,
      # or systemd) can transition hyrulecastle into S4, which powers down the NIC and breaks WoWLAN.
      systemd.sleep.settings.Sleep = {
        SuspendState = "mem";
        MemorySleepMode = "deep";
        AllowSuspend = "yes";
        AllowHibernation = "no";
        AllowHybridSleep = "no";
        AllowSuspendThenHibernate = "no";
      };

      hardware.graphics = {
        enable = true;
        extraPackages = with pkgs; [ libva-vdpau-driver libvdpau-va-gl ];
      };

      # Keep Wake-on-WLAN (Wi-Fi, Intel CNVi phy0/wlp0s20f3) and Wake-on-LAN (Ethernet, enp7s0)
      # armed across reboots and Wi-Fi reconnects so hyrulecastle can be woken from S3 sleep
      # via a LAN Magic Packet (e.g., from a home Tailscale relay).
      #
      # 1. NetworkManager global defaults: any connection profile left at "default" (0x1)
      #    automatically uses Magic Packet wake (bitmask 8 = 0x8 for Wi-Fi, 64 = 0x40 for Ethernet).
      networking.networkmanager.settings.connection = {
        "wifi.wake-on-wlan" = 8;
        "ethernet.wake-on-lan" = 64;
      };

      # 2. Wired Ethernet (RTL8111H) Magic Packet WoL at boot if a cable is connected.
      networking.interfaces.enp7s0.wakeOnLan.enable = true;

      # 3. Boot-time safety net for Wi-Fi WoWLAN: arms magic-packet directly on phy0 via `iw`,
      #    which also enables PCI wakeup (/sys/bus/pci/devices/0000:00:14.3/power/wakeup) and
      #    ACPI wakeup (CNVW S3 *enabled) even before NetworkManager reconnects.
      systemd.services.wowlan-arm = {
        description = "Arm WoWLAN Magic Packet on phy0";
        after = [ "network-online.target" ];
        wants = [ "network-online.target" ];
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = "${pkgs.iw}/bin/iw phy phy0 wowlan enable magic-packet";
        };
      };
    };
}