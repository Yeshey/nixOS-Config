{ inputs, ... }:
{
  flake.modules.nixos.managed-containers =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      hostConfig = config;
      hostPkgs = pkgs;
      enabledContainers = lib.filterAttrs (_: c: c.enable) config.managedContainers;

      emptyMaskDir = "/var/lib/managed-containers/.empty";

      mkNetCheckPkg =
        name: cfg:
        let
          internal = cfg._internal;
          hostPortsStr = lib.concatStringsSep " " (map (p: toString p.hostPort) cfg.hostServicePorts);
        in
        hostPkgs.writeShellApplication {
          name = "container-net-check";
          runtimeInputs = with hostPkgs; [
            coreutils
            curl
            gawk
            glibc.bin
            gnused
            iproute2
            iputils
          ];
          text = ''
            set -euo pipefail

            echo "=== Managed Container Network ==="
            echo "Container:   ${name}"
            echo "Guest IP:    ${internal.localAddress} | Host GW: ${internal.hostAddress}"
            echo "Anonymized:  ${lib.boolToString cfg.anonymize}"
            echo "TZ / Host:   $(date +%Z) | $(uname -n)"
            echo "DNS (/etc/resolv.conf):"
            sed 's/^/  /' /etc/resolv.conf
            echo "Host service ports: ${if hostPortsStr == "" then "(none)" else hostPortsStr}"

            echo
            echo "=== Outbound IP / Tor Check ==="
            if resp="$(curl -fsS --max-time 25 https://check.torproject.org/api/ip 2>&1)"; then
              echo "  $resp"
            else
              echo "  FAILED: $resp"
            fi

            ${lib.optionalString cfg.anonymize ''
              echo
              echo "=== .onion Transparent Proxy Check ==="
              onion_host="duckduckgogg42xjoc72x3sjasowoarfbgcmvfimaftt6twagswzczad.onion"
              onion_ip="$(getent ahostsv4 "$onion_host" 2>/dev/null | awk '{print $1; exit}' || true)"
              if [ -n "$onion_ip" ]; then
                echo "  Mapped $onion_host -> $onion_ip"
                if curl -fsSI --max-time 30 -H "Host: $onion_host" "http://$onion_ip" >/dev/null; then
                  echo "  OK (.onion reachable via Tor transparent proxy)"
                else
                  echo "  FAILED (mapped to $onion_ip, but HTTP connect failed)"
                fi
              else
                echo "  FAILED (Tor DNSPort did not map .onion hostname)"
              fi
            ''}

            echo
            echo "=== Isolation Checks (expect blocked) ==="
            if curl -fsS --max-time 3 "http://${internal.hostAddress}:22" >/dev/null 2>&1; then
              echo "  WARNING: host port 22 unexpectedly reachable!"
            else
              echo "  Host SSH (${internal.hostAddress}:22): blocked (OK)"
            fi
            if ping -c 1 -W 2 1.1.1.1 >/dev/null 2>&1; then
              echo "  ICMP to 1.1.1.1: reachable${lib.optionalString cfg.anonymize " (WARNING: should be blocked when anonymized!)"}"
            else
              echo "  ICMP to 1.1.1.1: blocked (${if cfg.anonymize then "OK" else "filtered"})"
            fi
            if curl -6 -fsS --max-time 3 https://ifconfig.co >/dev/null 2>&1; then
              echo "  WARNING: IPv6 unexpectedly reachable!"
            else
              echo "  IPv6 outbound: blocked (OK)"
            fi
          '';
        };

      # Guest introspection option module injected into every managed container so
      # service modules (e.g. hermes-agent) can adapt cleanly without hardcoding IPs.
      mkGuestInfoModule = name: cfg: {
        key = "managed-container-info-${name}";
        options.managedContainer = {
          enable = lib.mkOption {
            type = lib.types.bool;
            default = true;
            readOnly = true;
            description = "True when this NixOS system is running inside a managedContainer.";
          };
          name = lib.mkOption {
            type = lib.types.str;
            default = name;
            readOnly = true;
          };
          hostAddress = lib.mkOption {
            type = lib.types.str;
            default = cfg._internal.hostAddress;
            readOnly = true;
          };
          localAddress = lib.mkOption {
            type = lib.types.str;
            default = cfg._internal.localAddress;
            readOnly = true;
          };
          anonymized = lib.mkOption {
            type = lib.types.bool;
            default = cfg.anonymize;
            readOnly = true;
          };
          selfRebuildEnabled = lib.mkOption {
            type = lib.types.bool;
            default = cfg.selfRebuild.enable;
            readOnly = true;
          };
          exposedPorts = lib.mkOption {
            type = lib.types.listOf lib.types.port;
            default = map (p: p.guestPort) cfg.exposePorts;
            readOnly = true;
          };
          hostServicePorts = lib.mkOption {
            type = lib.types.listOf lib.types.port;
            default = map (p: p.hostPort) cfg.hostServicePorts;
            readOnly = true;
          };
        };
      };

      mkGuestBaseModule =
        name: cfg:
        { ... }:
        {
          key = "managed-container-base-${name}";
          imports = [ (mkGuestInfoModule name cfg) ];

          system.stateVersion = lib.mkDefault hostConfig.system.stateVersion;

          # Firewall lives on the host veth (table inet managed-containers).
          networking.firewall.enable = lib.mkDefault false;

          nix = {
            settings.experimental-features = [
              "nix-command"
              "flakes"
            ];
            nixPath = lib.mkDefault [ "nixpkgs=${hostPkgs.path}" ];
          };

          environment.systemPackages =
            [ (mkNetCheckPkg name cfg) ]
            ++ lib.optional cfg.selfRebuild.enable hostConfig._managedContainersInternal.guestCli
            ++ lib.optionals cfg.shareHostPackages hostConfig.environment.systemPackages;

          # Ensure mc-admin group exists inside the guest when self-rebuild is enabled.
          users.groups = lib.mkIf cfg.selfRebuild.enable {
            ${cfg._internal.adminGroup}.gid = cfg._internal.adminGid;
          };
          users.users = lib.mkIf (cfg.selfRebuild.enable && cfg.selfRebuild.allowedUsers != [ ]) (
            lib.genAttrs cfg.selfRebuild.allowedUsers (_: {
              extraGroups = [ cfg._internal.adminGroup ];
            })
          );
        };

      # Priority 40 overrides even `lib.mkForce` (priority 50) in guest local.nix,
      # ensuring host-enforced network, DNS, pkgs sharing, and anonymization policies
      # cannot be weakened from inside the container.
      lock = lib.mkOverride 40;

      mkLockModule =
        name: cfg:
        let
          internal = cfg._internal;
          nameservers =
            if cfg.anonymize then
              [ internal.hostAddress ]
            else
              [
                "1.1.1.1"
                "9.9.9.9"
              ];
        in
        {
          key = "managed-container-lock-${name}";
          nixpkgs.pkgs = lock hostPkgs;

          networking = {
            hostName = lock name;
            enableIPv6 = lock false;
            useHostResolvConf = lock false;
            resolvconf.enable = lock false;
            nameservers = lock nameservers;
            search = lock [ ];
            # Keep point-to-point + default routes intact across live switch-to-configuration.
            interfaces.eth0.ipv4.routes = lock [
              {
                address = internal.hostAddress;
                prefixLength = 32;
              }
              {
                address = "0.0.0.0";
                prefixLength = 0;
                via = internal.hostAddress;
              }
            ];
          };

          services.resolved.enable = lock false;

          environment.etc."resolv.conf".text = lock (
            lib.concatMapStrings (ns: "nameserver ${ns}\n") nameservers
          );
        }
        // lib.optionalAttrs cfg.anonymize {
          time.timeZone = lock "UTC";
          services.timesyncd.enable = lock false;
          services.avahi.enable = lock false;
        };

      mkContainerSpec =
        name: cfg:
        let
          internal = cfg._internal;
          baseModules = [
            (mkGuestBaseModule name cfg)
          ]
          ++ cfg.modules
          ++ [ cfg.extraConfig ];
          lockModule = mkLockModule name cfg;
          nspawnCompatModule =
            { options, ... }:
            {
              key = "managed-container-nspawn-compat-${name}";
              nixpkgs =
                if options.nixpkgs ? hostPlatform then
                  { inherit (hostPkgs.stdenv) hostPlatform; }
                else
                  { localSystem = hostPkgs.stdenv.hostPlatform; };
              boot.isNspawnContainer = true;
              networking.useDHCP = false;
              networking.interfaces.eth0.ipv4.addresses = [
                {
                  address = internal.localAddress;
                  prefixLength = 32;
                }
              ];
            };
          mkSystem =
            localNixPath:
            (import "${toString hostPkgs.path}/nixos/lib/eval-config.nix" {
              system = null;
              specialArgs = { inherit inputs; } // cfg.specialArgs;
              modules =
                [ nspawnCompatModule ]
                ++ baseModules
                ++ [
                  localNixPath
                  lockModule
                ];
            }).config.system.build.toplevel;
        in
        {
          inherit baseModules lockModule mkSystem;
        };

      specs = lib.mapAttrs mkContainerSpec enabledContainers;
    in
    lib.mkIf (enabledContainers != { }) {
      # Publish evaluated helpers under separate internal option for self-rebuild.nix.
      _managedContainersInternal.containers = specs;

      # Shared host group for self-rebuild directory permissions.
      users.groups.mc-admin.gid = 61900;

      systemd.tmpfiles.rules =
        [
          "d /var/lib/managed-containers 0755 root root -"
          "d ${emptyMaskDir} 0555 root root -"
        ]
        ++ lib.concatLists (
          lib.mapAttrsToList (
            _: cfg:
            let
              internal = cfg._internal;
            in
            [
              "d ${internal.stateDir} 0755 root root -"
              "d ${internal.persistDir} 0755 root root -"
            ]
            ++ map (d: "d ${internal.persistDir}${d} 0755 root root -") cfg.persistentDirs
          ) enabledContainers
        );

      containers = lib.mapAttrs (
        name: cfg:
        let
          internal = cfg._internal;
          spec = specs.${name};
          persistBindMounts = lib.listToAttrs (
            map (d: {
              name = d;
              value = {
                hostPath = "${internal.persistDir}${d}";
                isReadOnly = false;
              };
            }) cfg.persistentDirs
          );
          nixDaemonMask = lib.optionalAttrs (!cfg.allowNixDaemon) {
            "/nix/var/nix/daemon-socket" = {
              hostPath = emptyMaskDir;
              isReadOnly = true;
            };
          };
        in
        {
          autoStart = cfg.autoStart;
          ephemeral = cfg.ephemeral;
          privateNetwork = true;
          privateUsers = "no";
          hostAddress = internal.hostAddress;
          localAddress = internal.localAddress;
          specialArgs = { inherit inputs; } // cfg.specialArgs;
          extraFlags = lib.optional cfg.anonymize "--timezone=off";
          bindMounts = persistBindMounts // nixDaemonMask // cfg.bindMounts;
          config = {
            imports = spec.baseModules ++ [ spec.lockModule ];
          };
        }
      ) enabledContainers;

      systemd.services = lib.mapAttrs' (
        name: cfg:
        let
          internal = cfg._internal;
          persistHostPaths = map (d: "${internal.persistDir}${d}") cfg.persistentDirs;
        in
        lib.nameValuePair "container@${name}" {
          after =
            [
              "network-online.target"
              "nftables.service"
              "systemd-tmpfiles-setup.service"
              "systemd-tmpfiles-resetup.service"
            ]
            ++ lib.optional cfg.anonymize "tor.service"
            ++ cfg.extraServiceAfter;
          wants = [ "network-online.target" ];
          requires =
            lib.optional cfg.anonymize "tor.service"
            ++ cfg.extraServiceRequires;
          unitConfig.RequiresMountsFor = [
            "/var/lib/managed-containers"
            internal.stateDir
          ] ++ persistHostPaths;
          preStart = lib.mkBefore ''
            ${hostPkgs.coreutils}/bin/install -d -m 0555 -o root -g root ${lib.escapeShellArg emptyMaskDir}
            ${hostPkgs.coreutils}/bin/install -d -m 0755 -o root -g root ${lib.escapeShellArg internal.stateDir} ${lib.escapeShellArg internal.persistDir}
            ${lib.concatMapStringsSep "\n" (
              d: "${hostPkgs.coreutils}/bin/install -d -m 0755 -o root -g root ${lib.escapeShellArg d}"
            ) persistHostPaths}
          '';
        }
      ) enabledContainers;
    };
}
