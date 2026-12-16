# Tank2Tank dedicated go-libp2p Circuit Relay v2 daemon + Caddy WSS terminator
#
# Public exposure:
#   - udp/4101 (v4 + v6): WebTransport + WebRTC-Direct (certhash-pinned)
#   - tcp/443 (v4 + v6): Caddy TLS (ACME shortlived IP certs) -> 127.0.0.1:4102 WS
#   - tcp/80  (v4 + v6): ACME HTTP-01 challenge
#   - 127.0.0.1:4102 is loopback-only and deliberately NOT opened in the firewall.
#
# See tank2tank/docs/DEPLOY_TONIGHT.md for the deployment runbook.
{ ... }:
{
  flake.modules.nixos.tank2tank-relay =
    { pkgs, lib, ... }:
    let
      relayPkg = pkgs.local.tank2tank-relay;
      # Oracle Cloud VCN 1:1 NATs the public IPv4 to the private NIC address
      # (enp0s6 = 10.0.0.184); it is not assigned to any local interface, so
      # listener bind directives must use the private IP. The site address
      # stays the public IP so Caddy/ACME issues the cert for 143.47.53.175.
      ipv4 = "143.47.53.175";
      privateIpv4 = "10.0.0.184";
      # The public IPv6 address IS assigned directly to enp0s6.
      ipv6 = "2603:c027:8700:c37e:0:531d:cd87:4b3f";
    in
    {
      systemd.services.tank2tank-relay = {
        description = "Tank2Tank dedicated go-libp2p Circuit Relay v2 daemon";
        wantedBy = [ "multi-user.target" ];
        after = [ "network-online.target" ];
        wants = [ "network-online.target" ];

        serviceConfig = {
          ExecStart = "${relayPkg}/bin/stress-relay";
          User = "tank2tank-relay";
          Group = "tank2tank-relay";

          # Persists /var/lib/tank2tank-relay/identity.key so the relay PeerID
          # survives restarts/reboots. Certhashes rotate on each daemon restart.
          StateDirectory = "tank2tank-relay";

          Restart = "always";
          RestartSec = "3s";
          LimitNOFILE = 65535;

          Environment = [
            "STRESS_RELAY_LISTEN=/ip4/127.0.0.1/tcp/4102/ws"
            "STRESS_RELAY_UDP_PORT=4101"
            "STRESS_RELAY_IDENTITY=/var/lib/tank2tank-relay/identity.key"
            "STRESS_MAX_RESERVATIONS=3000"
            "STRESS_MAX_RES_PER_IP=128"
            "STRESS_MAX_RES_PER_ASN=512"
            "STRESS_CONN_LOW=2000"
            "STRESS_CONN_HIGH=4500"
          ];

          # Hardening: the daemon only needs network sockets, the state
          # directory, and /proc for its own RELAY_STATS metrics.
          NoNewPrivileges = true;
          ProtectSystem = "strict";
          ProtectHome = true;
          PrivateTmp = true;
          PrivateDevices = true;
          ProtectKernelTunables = true;
          ProtectKernelModules = true;
          ProtectControlGroups = true;
          ProtectClock = true;
          ProtectHostname = true;
          RestrictNamespaces = true;
          RestrictRealtime = true;
          RestrictSUIDSGID = true;
          LockPersonality = true;
          CapabilityBoundingSet = "";
          AmbientCapabilities = "";
          RestrictAddressFamilies = [
            "AF_INET"
            "AF_INET6"
            "AF_UNIX"
            "AF_NETLINK"
          ];
        };
      };

      users.users.tank2tank-relay = {
        isSystemUser = true;
        group = "tank2tank-relay";
      };
      users.groups.tank2tank-relay = { };

      services.caddy = {
        enable = true;

        globalConfig = ''
          default_sni ${ipv4}
        '';

        virtualHosts.${ipv4} = {
          extraConfig = ''
            bind ${privateIpv4}
            tls {
              issuer acme {
                profile shortlived
                disable_tlsalpn_challenge
              }
            }
            reverse_proxy 127.0.0.1:4102
          '';
        };

        virtualHosts."[${ipv6}]" = {
          extraConfig = ''
            bind ${ipv6}
            tls {
              issuer acme {
                profile shortlived
                disable_tlsalpn_challenge
              }
            }
            reverse_proxy 127.0.0.1:4102
          '';
        };
      };

      networking.firewall = {
        allowedUDPPorts = [ 4101 ];
        allowedTCPPorts = [ 80 443 ];
        # 4102 is intentionally NOT opened: loopback behind Caddy only.
      };
    };
}
