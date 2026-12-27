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

      # On Intel Wireless-AC 9560 (9000-pu-b0-jf-b0-46.ucode), an iwlwifi UMAC firmware crash
      # after S3 WoWLAN resume can trigger an in-place SW reset that leaves wlp0s20f3 reporting
      # "associated" while passing zero traffic until the next roam/reassociation. Watch for
      # firmware restarts and bounce the NetworkManager connection if the gateway is unreachable.
      iwlwifiResetRecoveryScript = pkgs.writeShellScript "iwlwifi-reset-recovery" ''
        set -euo pipefail

        iface="wlp0s20f3"
        last_bounce=0

        ${pkgs.systemd}/bin/journalctl -k -f -n 0 -o cat --grep='iwlwifi.*restart completed' | while IFS= read -r _; do
          now="$(${pkgs.coreutils}/bin/date +%s)"
          if (( now - last_bounce < 30 )); then
            continue
          fi

          # Give the driver and AP a moment to resume normal traffic on their own.
          ${pkgs.coreutils}/bin/sleep 3

          gw="$(${pkgs.iproute2}/bin/ip -4 route show default dev "$iface" 2>/dev/null | ${pkgs.gawk}/bin/awk '{print $3; exit}' || true)"
          if [ -z "$gw" ]; then
            continue
          fi

          # Only bounce Wi-Fi if the gateway is actually unreachable after the firmware reset.
          if ${pkgs.iputils}/bin/ping -I "$iface" -c 2 -W 1 "$gw" >/dev/null 2>&1; then
            continue
          fi

          uuid="$(${pkgs.networkmanager}/bin/nmcli -t -f UUID,DEVICE connection show --active 2>/dev/null | ${pkgs.gawk}/bin/awk -F: -v dev="$iface" '$2 == dev {print $1; exit}' || true)"
          echo "iwlwifi firmware reset left $iface wedged (gateway $gw unreachable); reconnecting..."
          last_bounce="$(${pkgs.coreutils}/bin/date +%s)"

          ${pkgs.networkmanager}/bin/nmcli device disconnect "$iface" || true
          ${pkgs.coreutils}/bin/sleep 1
          if [ -n "$uuid" ]; then
            ${pkgs.networkmanager}/bin/nmcli connection up uuid "$uuid" || ${pkgs.networkmanager}/bin/nmcli device connect "$iface" || true
          else
            ${pkgs.networkmanager}/bin/nmcli device connect "$iface" || true
          fi
        done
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
      # The RTX 2060 Mobile's VirtualLink UCSI controller (0000:01:00.3) has no wired
      # USB-C port on the Legion Y540, causing boot-time I2C timeout (-110) errors.
      # Blacklist only ucsi_ccg so i2c_nvidia_gpu stays bound and keeps 01:00.3 in D3hot,
      # while ucsi_acpi continues handling the laptop's real Intel USB-C port.
      boot.blacklistedKernelModules = [ "ucsi_ccg" ];
      boot.extraModulePackages = [ ];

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
        # Mitigate Intel Wireless-AC 9560 (9000-pu-b0-jf-b0-46.ucode) UMAC firmware crashes
        # (NMI_INTERRUPT_UMAC_FATAL / ADVANCED_SYSASSERT) on 5 GHz after S3 WoWLAN resume.
        options iwlwifi power_save=0
        options iwlmvm power_scheme=1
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

      # Keep NVIDIA driver state (including battery clock locks) alive across client exits,
      # and ensure TuneD runs after nvidia-persistenced so battery boot clock locks always stick.
      hardware.nvidia.nvidiaPersistenced = true;

      systemd.services.tuned = {
        after = [ "nvidia-persistenced.service" ];
        wants = [ "nvidia-persistenced.service" ];
      };

      # Battery-safe TuneD profile for Legion Y540 (aging 3-cell 57 Wh L17M3PG2 pack):
      # On battery, firmware still leaves CPU RAPL at 45/90 W (MMIO) / 70/107 W (MSR) and
      # RTX 2060 Mobile at 50 W (with `nvidia-smi -pl` unsupported by VBIOS), allowing
      # simultaneous CPU+GPU workloads to spike past BMS under-voltage/over-current cutoff.
      # Cap CPU to 15 W PL1 / 20 W PL2 (no turbo) and lock GPU clock to <= 900 MHz (~20 W)
      # whenever unplugged; TuneD automatically restores full AC limits when plugged back in.
      services.tuned = {
        # tuned-ppd requires a 1-to-1 mapping in [battery], so each desktop mode gets its
        # own battery profile name inheriting the same safe hardware power ceiling.
        ppdSettings.battery = {
          power-saver = "hyrulecastle-battery-powersave";
          balanced = "hyrulecastle-battery-balanced";
          performance = "hyrulecastle-battery-performance";
        };

        profiles = {
          hyrulecastle-battery = {
            main.summary = "Legion Y540 battery-safe power ceiling (CPU 15/20 W + GPU <= 900 MHz)";
            cpu.boost = 0;
            sysfs = {
              "/sys/class/powercap/intel-rapl:0/constraint_0_power_limit_uw" = "15000000";
              "/sys/class/powercap/intel-rapl:0/constraint_1_power_limit_uw" = "20000000";
              "/sys/class/powercap/intel-rapl-mmio:0/constraint_0_power_limit_uw" = "15000000";
              "/sys/class/powercap/intel-rapl-mmio:0/constraint_1_power_limit_uw" = "20000000";
            };
            script_gpu = {
              type = "script";
              script = "/etc/tuned/profiles/hyrulecastle-battery/script.sh";
            };
          };

          hyrulecastle-battery-powersave.main = {
            summary = "Legion Y540 power-saver on battery with hardware power ceiling";
            include = "powersave,hyrulecastle-battery";
          };

          hyrulecastle-battery-balanced.main = {
            summary = "Legion Y540 balanced on battery with hardware power ceiling";
            include = "balanced-battery,hyrulecastle-battery";
          };

          hyrulecastle-battery-performance.main = {
            summary = "Legion Y540 capped performance on battery with hardware power ceiling";
            include = "balanced-battery,hyrulecastle-battery";
          };
        };
      };

      # Must be a regular file (mode != symlink) inside /etc/tuned/profiles/ so TuneD's
      # _safe_script_path (os.path.realpath) permits executing it.
      environment.etc."tuned/profiles/hyrulecastle-battery/script.sh" = {
        mode = "0755";
        text = ''
          #!${pkgs.bash}/bin/bash
          nvidia_smi="${lib.getExe' config.hardware.nvidia.package.bin "nvidia-smi"}"
          case "$1" in
            start)  "$nvidia_smi" -lgc 300,900 >/dev/null 2>&1 || true ;;
            stop)   "$nvidia_smi" -rgc >/dev/null 2>&1 || true ;;
            verify) exit 0 ;;
          esac
          exit 0
        '';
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

      # 4. Self-heal wlp0s20f3 if an iwlwifi firmware SW reset leaves the link wedged.
      systemd.services.iwlwifi-reset-recovery = {
        description = "Reconnect wlp0s20f3 if an iwlwifi firmware reset wedges traffic";
        after = [ "NetworkManager.service" "systemd-journald.service" ];
        wants = [ "NetworkManager.service" ];
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          Type = "simple";
          ExecStart = "${iwlwifiResetRecoveryScript}";
          Restart = "always";
          RestartSec = "5s";
        };
      };
    };
}