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
          Swarm = {
            RelayService.Enabled = true;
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

      # Durable Tank2Tank gossipsub topic subscription keeper so Kubo always
      # forwards discovery + game bootstrap topics across reboots with zero
      # external checkout or ad-hoc shell scripts.
      systemd.services.tank2tank-pubsub-forward = {
        description = "Tank2Tank: keep Kubo subscribed to game discovery/gossipsub topics";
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
            "$IPFS" --api "$API" pubsub sub "tank2tank/v1" >/dev/null &
            "$IPFS" --api "$API" pubsub sub "_peer-discovery._p2p._pubsub" >/dev/null &
            wait -n
          '';
        };
      };

      networking.firewall = {
        allowedTCPPorts = [ gatewayPort 4001 wsPort ];
        allowedUDPPorts = [ 4001 ];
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