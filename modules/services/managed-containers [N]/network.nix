{ ... }:
{
  flake.modules.nixos.managed-containers =
    { config, lib, ... }:
    let
      enabledContainers = lib.filterAttrs (_: c: c.enable) config.managedContainers;
      anonContainers = lib.filterAttrs (_: c: c.anonymize) enabledContainers;
      clearnetContainers = lib.filterAttrs (_: c: !c.anonymize) enabledContainers;

      hasAnon = anonContainers != { };
      allOnionServices = lib.foldl' (acc: x: acc // x) { } (
        lib.mapAttrsToList (
          name: cfg:
          lib.mapAttrs' (
            svcName: svc:
            lib.nameValuePair "mc-${name}-${svcName}" {
              version = svc.version;
              map = [
                {
                  port = svc.port;
                  target = {
                    addr = cfg._internal.localAddress;
                    port = svc.targetPort;
                  };
                }
              ];
            }
          ) cfg.onionServices
        ) enabledContainers
      );
      needTor = hasAnon || allOnionServices != { };

      # Dedicated ports so this never collides with host anonymize.nix (9040/9053).
      torTransPort = 9140;
      torDnsPort = 9153;
      virtualAddrNet = "10.192.0.0/10";

      portSet = ports: "{ ${lib.concatStringsSep ", " (map toString ports)} }";

      privateRanges = "{ 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 100.64.0.0/10, 169.254.0.0/16, 127.0.0.0/8 }";

      allVeths = lib.mapAttrsToList (_: c: ''"${c._internal.veth}"'') enabledContainers;
      allVethSet = "{ ${lib.concatStringsSep ", " allVeths} }";

      preroutingAnonRules = lib.concatStringsSep "\n" (
        lib.mapAttrsToList (
          _: cfg:
          let
            veth = cfg._internal.veth;
            hostAddr = cfg._internal.hostAddress;
            hostPorts = map (p: p.hostPort) cfg.hostServicePorts;
          in
          ''
            # --- ${veth} (anonymized via Tor) ---
            ${lib.optionalString (hostPorts != [ ]) ''
              iifname "${veth}" ip daddr ${hostAddr} tcp dport ${portSet hostPorts} return
            ''}
            iifname "${veth}" udp dport 53 redirect to :${toString torDnsPort}
            iifname "${veth}" ip daddr ${hostAddr} return
            iifname "${veth}" ip daddr ${virtualAddrNet} meta l4proto tcp redirect to :${toString torTransPort}
            iifname "${veth}" ip daddr ${privateRanges} return
            iifname "${veth}" meta l4proto tcp redirect to :${toString torTransPort}
          ''
        ) anonContainers
      );

      inputRules = lib.concatStringsSep "\n" (
        lib.mapAttrsToList (
          _: cfg:
          let
            veth = cfg._internal.veth;
            hostAddr = cfg._internal.hostAddress;
            hostPorts = map (p: p.hostPort) cfg.hostServicePorts;
          in
          ''
            # --- ${veth} input policy (fail-closed) ---
            iifname "${veth}" ct state invalid drop
            iifname "${veth}" ct state established,related accept
            ${lib.optionalString cfg.anonymize ''
              iifname "${veth}" ip daddr ${hostAddr} ct status dnat tcp dport ${toString torTransPort} accept
              iifname "${veth}" ip daddr ${hostAddr} ct status dnat udp dport ${toString torDnsPort} accept
            ''}
            ${lib.optionalString (hostPorts != [ ]) ''
              iifname "${veth}" ip daddr ${hostAddr} tcp dport ${portSet hostPorts} accept
            ''}
            iifname "${veth}" reject with icmpx type admin-prohibited
          ''
        ) enabledContainers
      );

      forwardRules = lib.concatStringsSep "\n" (
        lib.mapAttrsToList (
          _: cfg:
          let
            veth = cfg._internal.veth;
          in
          if cfg.anonymize then
            ''
              # --- ${veth} forward killswitch (anonymized: zero clearnet forwarding) ---
              iifname "${veth}" reject with icmpx type admin-prohibited
              oifname "${veth}" drop
            ''
          else
            ''
              # --- ${veth} forward policy (isolated NAT: clearnet IPv4 only, no lateral/LAN/Tailscale/metadata) ---
              iifname "${veth}" meta nfproto ipv6 reject with icmpv6 admin-prohibited
              iifname "${veth}" ip daddr ${privateRanges} reject with icmpx type admin-prohibited
              iifname "${veth}" accept
              oifname "${veth}" ct state established,related accept
              oifname "${veth}" drop
            ''
        ) enabledContainers
      );

      postroutingRules = lib.concatStringsSep "\n" (
        lib.mapAttrsToList (
          _: cfg:
          ''
            ip saddr ${cfg._internal.localAddress} oifname != "${cfg._internal.veth}" masquerade
          ''
        ) clearnetContainers
      );
    in
    lib.mkIf (enabledContainers != { }) {
      networking.nftables.enable = true;
      boot.kernel.sysctl."net.ipv4.ip_forward" = lib.mkDefault 1;

      # Open only the exact permitted ports on each container veth in nixos-fw;
      # our priority (filter - 10) table drops everything else before nixos-fw runs.
      networking.firewall.interfaces = lib.mapAttrs' (
        _: cfg:
        lib.nameValuePair cfg._internal.veth {
          allowedTCPPorts =
            map (p: p.hostPort) cfg.hostServicePorts
            ++ lib.optional cfg.anonymize torTransPort;
          allowedUDPPorts = lib.optional cfg.anonymize torDnsPort;
        }
      ) enabledContainers;

      networking.nftables.tables.managed-containers = {
        family = "inet";
        content = ''
          chain prerouting {
            type nat hook prerouting priority dstnat; policy accept;
            ${preroutingAnonRules}
          }

          chain input {
            type filter hook input priority filter - 10; policy accept;
            ${inputRules}
          }

          chain forward {
            type filter hook forward priority filter - 10; policy accept;
            iifname ${allVethSet} ct state invalid drop
            oifname ${allVethSet} ct state invalid drop
            ${forwardRules}
          }

          chain postrouting {
            type nat hook postrouting priority srcnat; policy accept;
            ${postroutingRules}
          }
        '';
      };

      services.tor = lib.mkIf needTor {
        enable = true;
        enableGeoIP = lib.mkDefault false;
        openFirewall = lib.mkDefault false;
        settings = lib.mkIf hasAnon {
          # Wildcard bind avoids boot race with container veth creation; host firewall
          # and nftables strictly restrict access to anonymized container veths only.
          # IsolateClientAddr isolates Tor circuits per container IP.
          TransPort = [
            {
              addr = "0.0.0.0";
              port = torTransPort;
              IsolateClientAddr = true;
              IsolateDestAddr = true;
              IsolateDestPort = true;
            }
          ];
          DNSPort = [
            {
              addr = "0.0.0.0";
              port = torDnsPort;
              IsolateClientAddr = true;
            }
          ];
          VirtualAddrNetworkIPv4 = virtualAddrNet;
          AutomapHostsOnResolve = true;
          AutomapHostsSuffixes = [
            ".onion"
            ".exit"
          ];
          ClientRejectInternalAddresses = true;
        };
        relay.onionServices = lib.mkIf (allOnionServices != { }) allOnionServices;
      };
    };
}
