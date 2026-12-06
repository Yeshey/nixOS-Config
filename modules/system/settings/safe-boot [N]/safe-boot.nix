{
  flake.modules.nixos.safe-boot =
    { lib, pkgs, ... }:
    {
      # Native NixOS Secure Boot via Limine + sbctl (no third-party flake inputs required).
      #
      # Works on both x86_64-linux and aarch64-linux hosts, can be imported standalone or
      # alongside `systemd-boot` (which it disables), and automatically signs `fwupd-efi`
      # whenever `services.fwupd.enable = true`.
      #
      # For Windows dual-boot hosts (especially when Windows is on a separate ESP), add a
      # host-specific Limine entry using `efi_boot_entry` (sets UEFI BootNext without touching
      # TPM PCR 4, avoiding BitLocker/anti-cheat issues):
      #
      #   boot.loader.limine.extraEntries = ''
      #     /Windows
      #       protocol: efi_boot_entry
      #       entry: Windows Boot Manager
      #   '';
      environment.systemPackages = [ pkgs.sbctl ];

      boot.loader = {
        timeout = lib.mkDefault 2;
        efi = {
          canTouchEfiVariables = lib.mkDefault true;
          efiSysMountPoint = lib.mkDefault "/boot";
        };

        # Override `systemd-boot` if a host imports both modules.
        systemd-boot.enable = lib.mkForce false;

        limine = {
          enable = true;
          efiSupport = true;
          maxGenerations = lib.mkDefault 15;

          # Full Secure Boot chain of trust: embed BLAKE2B hash of limine.conf into the
          # signed EFI binary, verify kernel/initrd hashes, and disable the boot editor.
          enableEditor = false;
          enrollConfig = true;
          validateChecksums = true;
          panicOnChecksumMismatch = true;

          secureBoot = {
            enable = true;
            # Automatically creates keys on first rebuild if /var/lib/sbctl doesn't exist.
            # On impermanent hosts where /var/lib/sbctl is an empty persisted directory,
            # run `sudo sbctl create-keys` once before the first rebuild.
            autoGenerateKeys = true;
          };
        };
      };
    };
}
