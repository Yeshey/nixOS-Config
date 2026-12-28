# WebUI: http://skyloft.tailb6874b.ts.net:5001/webui
# Gateway (Content by CID): http://skyloft.tailb6874b.ts.net:8181/ipfs/<CID>
{ ... }:
{
  flake.modules.nixos.kubo =
    { pkgs, ... }:
    let
      port = 5001;
      gatewayPort = 8181;
      wsPort = 4002;
      host = "skyloft.tailb6874b.ts.net";
    in
    {
      nixpkgs.overlays = [
        (_final: prev: {
          # Repo is already v18; skip legacy Go migrations (fs-repo-11-to-12 fails to link on aarch64 in 26.11, and minRepoVersion > 0 has an arg-count bug upstream).
          kubo-fs-repo-migrations = prev.emptyDirectory;
        })
      ];

      services.kubo = {
        enable = true;
        package = pkgs.unstable.kubo;
        enableGC = true;
        autoMigrate = true;
        settings = {
          Datastore.StorageMax = "4GB";
          API.HTTPHeaders = {
            "Access-Control-Allow-Origin" = [
              "*"
              "http://${host}:${toString port}"
              "http://localhost:${toString port}"
              "http://127.0.0.1:${toString port}"
              "http://0.0.0.0:${toString port}"
              "https://webui.ipfs.io"
            ];
            "Access-Control-Allow-Methods" = [ "PUT" "POST" "GET" ];
          };
          Gateway.HTTPHeaders = {
            "Access-Control-Allow-Origin" = [ "*" ];
            "Access-Control-Allow-Methods" = [ "GET" "HEAD" "OPTIONS" ];
            "Access-Control-Allow-Headers" = [ "X-Requested-With" "Range" "User-Agent" "Accept" ];
          };
          Addresses = {
            API     = "/ip4/0.0.0.0/tcp/${toString port}";
            Gateway = "/ip4/0.0.0.0/tcp/${toString gatewayPort}";
            AppendAnnounce = [
              "/ip4/143.47.53.175/tcp/4001"
              "/ip4/143.47.53.175/tcp/${toString wsPort}/ws"
              "/ip4/143.47.53.175/udp/4001/quic-v1"
              "/ip4/143.47.53.175/udp/4001/quic-v1/webtransport"
              "/ip4/143.47.53.175/udp/4001/webrtc-direct"
              # Tank2Tank browser relay port (was the dedicated go-libp2p
              # daemon; Kubo now serves it directly). OCI VCN has ingress
              # for UDP 4101 (v4+v6) but NOT IPv4 UDP 4001, which is why
              # the udp/4001 IPv4 announce above is dropped in transit
              # (BUG-23) while 4101 dials land.
              "/ip4/143.47.53.175/udp/4101/quic-v1/webtransport"
              "/ip4/143.47.53.175/udp/4101/webrtc-direct"
              "/ip6/2603:c027:8700:c37e:0:531d:cd87:4b3f/udp/4101/quic-v1/webtransport"
              "/ip6/2603:c027:8700:c37e:0:531d:cd87:4b3f/udp/4101/webrtc-direct"
            ];
            Swarm = [
              "/ip4/0.0.0.0/tcp/4001"
              "/ip6/::/tcp/4001"
              "/ip4/0.0.0.0/tcp/${toString wsPort}/ws"
              "/ip6/::/tcp/${toString wsPort}/ws"
              "/ip4/0.0.0.0/udp/4001/quic-v1"
              "/ip4/0.0.0.0/udp/4001/quic-v1/webtransport"
              "/ip4/0.0.0.0/udp/4001/webrtc-direct"
              "/ip6/::/udp/4001/quic-v1"
              "/ip6/::/udp/4001/quic-v1/webtransport"
              "/ip6/::/udp/4001/webrtc-direct"
              "/ip4/0.0.0.0/udp/4101/quic-v1/webtransport"
              "/ip6/::/udp/4101/quic-v1/webtransport"
              "/ip4/0.0.0.0/udp/4101/webrtc-direct"
              "/ip6/::/udp/4101/webrtc-direct"
            ];
          };
          # skyloft sits behind Oracle Cloud VCN NAT (host private IP
          # 10.0.0.184, public 143.47.53.175 via VCN route — the :4001
          # ports are NOT port-forwarded, AutoNAT dialbacks to the IPv4
          # announce addr always fail). AutoNAT therefore reports
          # ReachabilityPrivate forever, and go-libp2p only starts the
          # circuit-v2 relay service (which registers the /hop handler)
          # on ReachabilityPublic — so `/libp2p/circuit/relay/0.2.0/hop`
          # was never advertised (QA: 6 consecutive audits, GAP-1 strict
          # prod-hop leg unprovable), even though IPv6 :4001 IS openly
          # reachable. Force public reachability (verified live:
          # hyrulecastle + local probes reach the IPv6 swarm addr) so
          # the relay service + /hop come up durably. Same knob Kubo's
          # own circuit-relay sharness test uses.
          Internal.Libp2pForceReachability = "public";
          AutoTLS.Enabled = true;
          # Client-only DHT mode: skyloft's Kubo only needs to pin/provide
          # Tank2Tank CIDs and act as a Circuit Relay v2 / GossipSub bootstrap
          # for browsers — serving full public Amino DHT routing filled ~3,970
          # of 4,500 ConnMgr slots and burned ~5.7 GiB RAM + ~44% of 1 ARM core.
          Routing.Type = "dhtclient";
          Swarm = {
            # Tank2Tank Circuit Relay v2 capacity (replaces the dedicated
            # go-libp2p relay daemon; values mirror its proven prod caps).
            # Kubo defaults cap reservations at 128 — past that browsers
            # join via gossip mesh but direct-WebRTC upgrades stop.
            # ResourceMgr needs no override: Kubo's computed defaults
            # scale with RAM/FDs and auto-raise System.ConnsInbound to
            # >= 2x ConnMgr.HighWater (live-verified: ConnsInbound 11982,
            # FD 262143 on this 24 GiB host).
            RelayService = {
              Enabled = true;
              MaxReservations = 3000;
              MaxReservationsPerIP = 128;
              MaxReservationsPerASN = 512;
              MaxCircuits = 16;
              ReservationTTL = "1h";
              BufferSize = 2048;
            };
            # Keep LowWater modest (300) so idle DHT peers don't sit at 4,000
            # connections, while HighWater = 4500 gives full burst headroom for
            # Tank2Tank browser joiners + active greeters.
            ConnMgr = {
              LowWater = 300;
              HighWater = 4500;
              GracePeriod = "1m";
            };
            # Allow localhost (Tailscale Serve WSS proxy on :8453 -> 127.0.0.1:4002)
            # and Tailscale CGNAT (100.64.0.0/10) peers instead of dropping them.
            AddrFilters = [
              "/ip4/10.0.0.0/ipcidr/8"
              "/ip4/169.254.0.0/ipcidr/16"
              "/ip4/172.16.0.0/ipcidr/12"
              "/ip4/192.0.0.0/ipcidr/24"
              "/ip4/192.0.2.0/ipcidr/24"
              "/ip4/192.168.0.0/ipcidr/16"
              "/ip4/198.18.0.0/ipcidr/15"
              "/ip4/198.51.100.0/ipcidr/24"
              "/ip4/203.0.113.0/ipcidr/24"
              "/ip4/240.0.0.0/ipcidr/4"
              "/ip6/100::/ipcidr/64"
              "/ip6/2001:2::/ipcidr/48"
              "/ip6/2001:db8::/ipcidr/32"
              "/ip6/fc00::/ipcidr/7"
              "/ip6/fe80::/ipcidr/10"
            ];
          };
          Pubsub = {
            Enabled = true;
            Router = "gossipsub";
          };
          Experimental.Libp2pStreamMounting = true;
        };
      };

      # Durable Tank2Tank gossipsub topic subscription keeper so Kubo forwards
      # ONLY low-rate control (`tank2tank/ctrl/v1`: greeters, peer intros, signed
      # upgrade manifests) and peer-discovery (`_peer-discovery._p2p._pubsub`)
      # across reboots — keeping 20 Hz gameplay (`tank2tank/v1` + spatial shards)
      # strictly browser-to-browser with zero gameplay load on skyloft.
      systemd.services.tank2tank-pubsub-forward = {
        description = "Tank2Tank: keep Kubo subscribed to control & discovery gossipsub topics";
        after = [ "ipfs.service" ];
        requires = [ "ipfs.service" ];
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          Type = "simple";
          User = "ipfs";
          Group = "ipfs";
          Restart = "always";
          RestartSec = "3s";
          ExecStart = pkgs.writeShellScript "tank2tank-pubsub-forward" ''
            set -euo pipefail
            IPFS="${pkgs.unstable.kubo}/bin/ipfs"
            API="/ip4/127.0.0.1/tcp/${toString port}"
            # Wait briefly for Kubo RPC to accept requests
            for _ in $(seq 1 30); do
              if "$IPFS" --api "$API" id >/dev/null 2>&1; then
                break
              fi
              sleep 1
            done
            trap 'kill 0 2>/dev/null || true' EXIT INT TERM
            "$IPFS" --api "$API" pubsub sub "tank2tank/ctrl/v1" >/dev/null &
            "$IPFS" --api "$API" pubsub sub "_peer-discovery._p2p._pubsub" >/dev/null &
            wait -n
          '';
        };
      };

      # Pin the effective FD ceiling explicitly (matches the live
      # process limit) so a nixpkgs unit-default change cannot strand
      # the raised ConnMgr/relay caps below the process limit.
      systemd.services.ipfs.serviceConfig.LimitNOFILE = 524288;

      # Public WSS terminator for browsers (was the Go relay's Caddy):
      # LE shortlived IP certs on :443 -> Kubo WS swarm 127.0.0.1:4002.
      # Oracle VCN 1:1 NATs the public IPv4 to 10.0.0.184 (not assigned
      # locally), so the v4 vhost binds the private NIC IP while the
      # site address stays public for ACME. IPv6 is assigned directly.
      services.caddy = {
        enable = true;

        globalConfig = ''
          default_sni 143.47.53.175
        '';

        virtualHosts."143.47.53.175" = {
          extraConfig = ''
            bind 10.0.0.184
            tls {
              issuer acme {
                profile shortlived
                disable_tlsalpn_challenge
              }
            }
            reverse_proxy 127.0.0.1:${toString wsPort}
          '';
        };

        virtualHosts."[2603:c027:8700:c37e:0:531d:cd87:4b3f]" = {
          extraConfig = ''
            bind 2603:c027:8700:c37e:0:531d:cd87:4b3f
            tls {
              issuer acme {
                profile shortlived
                disable_tlsalpn_challenge
              }
            }
            reverse_proxy 127.0.0.1:${toString wsPort}
          '';
        };
      };

      # Allow Caddy to bind the explicit IPv6 address before SLAAC/DAD finishes
      # at boot, and retry on transient startup failures.
      boot.kernel.sysctl."net.ipv6.ip_nonlocal_bind" = 1;
      systemd.services.caddy.serviceConfig = {
        Restart = "on-failure";
        RestartSec = "5s";
      };

      networking.firewall = {
        allowedTCPPorts = [ gatewayPort 4001 wsPort 80 443 ];
        allowedUDPPorts = [ 4001 4101 ];
        interfaces.tailscale0.allowedTCPPorts = [ port gatewayPort 4001 wsPort ];
      };

      environment.systemPackages =
        let
          kuboDesktopItem = pkgs.makeDesktopItem {
            name = "Kubo IPFS";
            desktopName = "Kubo IPFS";
            genericName = "Kubo IPFS";
            exec = ''xdg-open "http://localhost:${toString port}/webui"'';
            icon = "firefox";
            categories = [ "GTK" "X-WebApps" ];
            mimeTypes = [ "text/html" "text/xml" "application/xhtml_xml" ];
          };
        in
        [ kuboDesktopItem ];
    };
}