{ ... }:
{
  flake.modules.nixos.managed-containers =
    { config, lib, ... }:
    let
      inherit (lib) mkEnableOption mkOption types;

      exposePortSubmodule = types.submodule (
        { config, ... }:
        {
          options = {
            guestPort = mkOption {
              type = types.port;
              description = "TCP port listening inside the container.";
            };
            hostPort = mkOption {
              type = types.port;
              default = config.guestPort;
              description = "TCP port bound on the host. Defaults to guestPort.";
            };
            hostAddress = mkOption {
              type = types.str;
              default = "127.0.0.1";
              description = "Host IP address to bind the forwarder on (default loopback for reverse proxies / Tailscale Serve).";
            };
          };
        }
      );

      hostServicePortSubmodule = types.submodule {
        options = {
          hostPort = mkOption {
            type = types.port;
            description = "TCP port exposed to the container on its gateway address (10.233.<idx>.1).";
          };
          proxy = mkOption {
            type = types.bool;
            default = false;
            description = ''
              Whether to spawn a `systemd-socket-proxyd` listener on `10.233.<idx>.1:<hostPort>`
              forwarding to `targetAddress:targetPort`. Set `true` for host services bound
              strictly to `127.0.0.1`; leave `false` for services already bound to `0.0.0.0`/`::`.
            '';
          };
          targetAddress = mkOption {
            type = types.str;
            default = "127.0.0.1";
            description = "Host address to forward to when `proxy = true` (defaults to host loopback).";
          };
          targetPort = mkOption {
            type = types.nullOr types.port;
            default = null;
            description = "Target port on targetAddress when `proxy = true`. Defaults to hostPort.";
          };
        };
      };

      onionServiceSubmodule = types.submodule (
        { config, ... }:
        {
          options = {
            port = mkOption {
              type = types.port;
              default = 80;
              description = "Public port on the .onion hidden service.";
            };
            targetPort = mkOption {
              type = types.port;
              default = config.port;
              description = "TCP port inside the container to forward .onion traffic to.";
            };
            version = mkOption {
              type = types.enum [ 3 ];
              default = 3;
              description = "Tor onion service protocol version.";
            };
          };
        }
      );

      containerSubmodule = types.submodule (
        { name, config, ... }:
        let
          idx = toString config.subnetIndex;
          stateDir = "/var/lib/managed-containers/${name}";
        in
        {
          options = {
            enable = mkOption {
              type = types.bool;
              default = true;
              description = "Whether to enable this managed NixOS container.";
            };

            autoStart = mkOption {
              type = types.bool;
              default = true;
              description = "Start the container automatically at host boot.";
            };

            ephemeral = mkOption {
              type = types.bool;
              default = true;
              description = ''
                Use an ephemeral container rootfs. Only paths in `persistentDirs`,
                `bindMounts`, and `/etc/nixos` (when `selfRebuild.enable` is true)
                persist across container restarts.
              '';
            };

            subnetIndex = mkOption {
              type = types.ints.between 1 254;
              description = ''
                Unique subnet index (1..254). Assigns host 10.233.<idx>.1 and
                container 10.233.<idx>.2 on veth interface ve-<name>.
              '';
            };

            anonymize = mkOption {
              type = types.bool;
              default = false;
              description = ''
                Host-enforced fail-closed Tor transparent proxy + nftables killswitch.
                When true, all outbound TCP and DNS from the container are transparently
                routed through isolated Tor circuits, IPv6/UDP/ICMP/LAN/Tailscale leaks
                are dropped at the host veth, timezone is locked to UTC, and host
                nix-daemon access is disabled by default.
              '';
            };

            allowNixDaemon = mkOption {
              type = types.bool;
              default = !config.anonymize;
              defaultText = lib.literalExpression "!config.anonymize";
              description = ''
                Whether to expose the host's `/nix/var/nix/daemon-socket` inside the
                container. Disabled by default when `anonymize = true` so the container
                cannot bypass Tor via host nix-daemon fetches.
              '';
            };

            shareHostPackages = mkOption {
              type = types.bool;
              default = false;
              description = "Also include the host's `environment.systemPackages` inside the container.";
            };

            modules = mkOption {
              type = types.listOf types.deferredModule;
              default = [ ];
              description = "NixOS modules (e.g. `inputs.self.modules.nixos.<service>`) imported inside this container.";
            };

            extraConfig = mkOption {
              type = types.deferredModule;
              default = { };
              description = "Inline NixOS configuration merged into this container.";
            };

            specialArgs = mkOption {
              type = types.attrsOf types.unspecified;
              default = { };
              description = "Extra `specialArgs` passed to modules evaluated inside the container (`inputs` is always passed).";
            };

            exposePorts = mkOption {
              type = types.listOf exposePortSubmodule;
              default = [ ];
              description = "TCP ports forwarded from host into the container via `systemd-socket-proxyd`.";
            };

            hostServicePorts = mkOption {
              type = types.listOf hostServicePortSubmodule;
              default = [ ];
              description = ''
                Opt-in host TCP services bridged into the container on its gateway IP
                (`10.233.<idx>.1:<hostPort>`). Explicitly allowed in nftables even when
                `anonymize = true`.
              '';
            };

            onionServices = mkOption {
              type = types.attrsOf onionServiceSubmodule;
              default = { };
              description = "Optional Tor v3 onion services on the host forwarding into this container.";
            };

            persistentDirs = mkOption {
              type = types.listOf types.str;
              default = [ ];
              description = ''
                Absolute paths inside the container persisted on the host under
                `/var/lib/managed-containers/<name>/persist<path>`.
              '';
            };

            bindMounts = mkOption {
              type = types.attrsOf types.unspecified;
              default = { };
              description = "Additional NixOS container bindMounts (e.g. read-only sops secrets from the host).";
            };

            extraServiceAfter = mkOption {
              type = types.listOf types.str;
              default = [ ];
              description = "Additional systemd units that `container@<name>.service` orders after.";
            };

            extraServiceRequires = mkOption {
              type = types.listOf types.str;
              default = [ ];
              description = "Additional systemd units required by `container@<name>.service`.";
            };

            selfRebuild = {
              enable = mkOption {
                type = types.bool;
                default = true;
                description = ''
                  Allow users/agents inside the container to edit `/etc/nixos/local.nix`
                  and trigger host-validated live rebuilds via `container-rebuild`.
                '';
              };

              allowedUsers = mkOption {
                type = types.listOf types.str;
                default = [ ];
                description = ''
                  Guest users granted membership in `mc-admin` (GID 61900) so they can
                  edit `/etc/nixos/local.nix` and run `container-rebuild` without root.
                '';
              };

              pinnedInputs = mkOption {
                type = types.listOf types.unspecified;
                default = [ ];
                description = ''
                  Extra flake inputs (e.g. `inputs.hermes-agent`) to pin in the host
                  `/nix/store` as GC roots so `container-rebuild` never needs to re-fetch
                  them from GitHub during live container rebuilds.
                '';
              };
            };

            _internal = mkOption {
              type = types.attrsOf types.unspecified;
              internal = true;
              default = { };
              description = "Computed internal wiring shared across managed-containers submodules.";
            };
          };

          config._internal = {
            hostAddress = "10.233.${idx}.1";
            localAddress = "10.233.${idx}.2";
            veth = "ve-${name}";
            inherit stateDir;
            persistDir = "${stateDir}/persist";
            etcNixosDir = "${stateDir}/etc-nixos";
            rebuildDir = "${stateDir}/rebuild";
            adminGid = 61900;
            adminGroup = "mc-admin";
          };
        }
      );

      enabledContainers = lib.filterAttrs (_: c: c.enable) config.managedContainers;
      subnetIndices = lib.mapAttrsToList (_: c: c.subnetIndex) enabledContainers;
      allExposedBindings = lib.concatLists (
        lib.mapAttrsToList (
          _: c: map (p: "${p.hostAddress}:${toString p.hostPort}") c.exposePorts
        ) enabledContainers
      );
    in
    {
      options._managedContainersInternal = mkOption {
        type = types.attrsOf types.unspecified;
        internal = true;
        default = { };
        description = "Internal evaluated container build helpers (separate option to prevent recursion).";
      };

      options.managedContainers = mkOption {
        type = types.attrsOf containerSubmodule;
        default = { };
        description = ''
          Reusable, network-isolated NixOS containers sharing the host Nix store and
          `pkgs` overlays, with host-controlled Tor anonymization, port bridges, and
          safe guest self-rebuild via `/etc/nixos/local.nix`.
        '';
      };

      config.assertions =
        (lib.mapAttrsToList (name: c: {
          assertion = builtins.stringLength name <= 11 && !(lib.hasInfix "_" name);
          message = "managedContainers.${name}: container name must be <= 11 chars and contain no underscores (for Linux veth ve-${name}).";
        }) enabledContainers)
        ++ (lib.mapAttrsToList (name: c: {
          assertion = lib.all (d: lib.hasPrefix "/" d) c.persistentDirs;
          message = "managedContainers.${name}.persistentDirs: all paths must be absolute (start with '/').";
        }) enabledContainers)
        ++ (lib.mapAttrsToList (name: c:
          let
            ports = map (p: p.hostPort) c.hostServicePorts;
          in
          {
            assertion = builtins.length ports == builtins.length (lib.unique ports);
            message = "managedContainers.${name}.hostServicePorts: duplicate hostPort entries.";
          }
        ) enabledContainers)
        ++ [
          {
            assertion = builtins.length subnetIndices == builtins.length (lib.unique subnetIndices);
            message = "managedContainers: every enabled container must have a unique subnetIndex.";
          }
          {
            assertion = builtins.length allExposedBindings == builtins.length (lib.unique allExposedBindings);
            message = "managedContainers: duplicate hostAddress:hostPort in exposePorts across containers.";
          }
        ];
    };
}
