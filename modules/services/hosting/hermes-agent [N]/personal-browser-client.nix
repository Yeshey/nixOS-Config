{ ... }:
{
  flake.modules.nixos.hermes-browse-client =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.services.hermes-browse-client;
      proxyBin = "${pkgs.systemd}/lib/systemd/systemd-socket-proxyd";
    in
    {
      options.services.hermes-browse-client = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = ''
            Forward `127.0.0.1:<localPort>` over Tailscale to a remote Hermes host's
            OpenCode Browse relay (`<relayHost>:<relayPort>`). Needed so Gecko/Firefox-based
            browsers (such as Floorp) running the OpenCode Browse WebExtension (which strictly
            requires a loopback relay address) can connect seamlessly over Tailscale.
          '';
        };

        relayHost = lib.mkOption {
          type = lib.types.str;
          example = "100.97.153.5";
          description = "Tailscale IP or hostname of the remote Hermes host running the browse relay bridge.";
        };

        relayPort = lib.mkOption {
          type = lib.types.port;
          default = 19988;
          description = "TCP port on `relayHost` exposing the browse relay bridge.";
        };

        localPort = lib.mkOption {
          type = lib.types.port;
          default = 19988;
          description = "Local loopback TCP port to listen on for the browser extension.";
        };
      };

      config = lib.mkIf cfg.enable {
        systemd.sockets.hermes-browse-proxy = {
          description = "Local loopback proxy socket for remote Hermes OpenCode Browse relay";
          wantedBy = [ "sockets.target" ];
          listenStreams = [ "127.0.0.1:${toString cfg.localPort}" ];
        };

        systemd.services.hermes-browse-proxy = {
          description = "Local loopback proxy to remote Hermes OpenCode Browse relay";
          requires = [ "hermes-browse-proxy.socket" ];
          after = [
            "hermes-browse-proxy.socket"
            "network.target"
          ];
          serviceConfig = {
            ExecStart = "${proxyBin} --exit-idle-time=infinity ${cfg.relayHost}:${toString cfg.relayPort}";
            DynamicUser = true;
            PrivateTmp = true;
            NoNewPrivileges = true;
            ProtectSystem = "strict";
            ProtectHome = true;
          };
        };
      };
    };
}
