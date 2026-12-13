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
          AutoTLS.Enabled = true;
          Swarm.RelayService.Enabled = true;
          Pubsub = {
            Enabled = true;
            Router = "gossipsub";
          };
          Experimental.Libp2pStreamMounting = true;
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