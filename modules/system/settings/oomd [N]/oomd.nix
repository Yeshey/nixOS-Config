{
  flake.modules.nixos.oomd =
    { config, lib, ... }:
    let
      isContainer = config.boot.isContainer;
    in
    {
      # Disable systemd-oomd inside containers (e.g. LXC host onikao): unprivileged
      # containers often lack cgroup/PSI isolation or expose host-global /proc/pressure/memory,
      # and container memory limits should be managed by the host/hypervisor instead.
      systemd.oomd = {
        enable = lib.mkDefault (!isContainer);
        # Catastrophe backstop on bare-metal/VM hosts: only intervenes if global root
        # PSI full memory stall stays above 80% continuously for 30s.
        enableRootSlice = lib.mkDefault (!isContainer);
        # Never monitor system.slice: avoids false-positive kills on long-running
        # server/inference workloads (llama-swap via WoL, minecraft, docker, nix-daemon).
        enableSystemSlice = lib.mkDefault false;
        # Leaves enableUserSlices at nixpkgs's default (false) on headless servers
        # (system-cli / skyloft) so batch jobs, SSH/deploy-rs sessions, or user-level
        # services (t3code, rclone) aren't killed on 60% pressure spikes;
        # system-desktop-tier enables it via mkDefault true for desktop hosts.
        enableUserSlices = lib.mkIf isContainer (lib.mkForce false);
        settings.OOM = lib.mkIf (!isContainer) {
          DefaultMemoryPressureLimit = lib.mkDefault "60%";
          DefaultMemoryPressureDurationSec = lib.mkDefault "30s";
        };
      };

      # Intentionally do NOT set ManagedOOMSwap=kill on -.slice (matching nixpkgs upstream):
      # ManagedOOMSwap ignores PSI pressure and kills solely on %RAM + %Swap, which causes
      # false-positive kills on zswap-heavy hosts (e.g. kakariko at 55% zswap) when swapped
      # pages sit cold and compressed in RAM with 0% actual thrashing.

      # Upstream nixpkgs oomd.nix does not wire restartTriggers for oomd.conf; restart
      # systemd-oomd automatically whenever oomd.conf changes on nixos-rebuild switch.
      systemd.services.systemd-oomd = lib.mkIf (!isContainer) {
        restartTriggers = [
          config.environment.etc."systemd/oomd.conf".source
        ];
      };

      # Root slice catastrophe backstop (80% sustained full PSI stall for 30s).
      systemd.slices."-" = lib.mkIf (!isContainer) {
        sliceConfig = {
          ManagedOOMMemoryPressureLimit = lib.mkOverride 900 "80%";
        };
      };

      # When enableUserSlices is turned on (e.g. system-desktop-tier), intervene earlier
      # (60%) on runaway user apps / orphaned SSH scopes.
      systemd.slices."user" = lib.mkIf (!isContainer && config.systemd.oomd.enableUserSlices) {
        sliceConfig = {
          ManagedOOMMemoryPressureLimit = lib.mkOverride 900 "60%";
        };
      };
    };
}
