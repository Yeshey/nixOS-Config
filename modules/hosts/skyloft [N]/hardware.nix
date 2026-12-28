{
  flake.modules.nixos.skyloft =
    { modulesPath, ... }:
    {
      imports =
        [ (modulesPath + "/profiles/qemu-guest.nix")
        ];

      boot.initrd.availableKernelModules = [ "xhci_pci" "virtio_pci" "virtio_scsi" "usbhid" ];
      boot.initrd.kernelModules = [ ];
      boot.kernelModules = [ ];
      boot.extraModulePackages = [ ];

      # 16 GiB backing swapfile so zswap (zstd, max_pool_percent=35) has enough swap slots
      # to keep idle services compressed in RAM while llama.cpp Qwen4 runs up to 160K context
      # (4 GiB left only 641 MiB free at 16K tokens before full KV + checkpoints even filled).
      swapDevices = [
        { device = "/swap/swapfile"; size = 16*1024;
          priority = 0; # Higher numbers indicate higher priority.
        }
      ];
    };
}