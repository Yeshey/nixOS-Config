{ inputs, ... }:
{
  flake.modules.nixos.tailscale-skyloft =
    { config, lib, pkgs, ... }:
    let
      hostname = "skyloft.tailb6874b.ts.net";

      # Add HTTPS proxy services here: external port -> local backend.
      httpsServices = {
        "8443" = "http://127.0.0.1:3000";  # Forgejo
        "8444" = "http://127.0.0.1:9120";  # Hermes Agent Webapp
        "8445" = "http://127.0.0.1:3773";  # T3 Code (must be kept here so `serve set-raw` does not wipe it)
        "8446" = "http://127.0.0.1:20128"; # OmniRoute
        "8447" = "http://127.0.0.1:11111"; # open-webui
        "8448" = "http://127.0.0.1:1337";  # OliveTin
        "8449" = "http://127.0.0.1:8083";  # OwnTracks
        "9444" = "http://127.0.0.1:2998";  # code-server
      };

      # Add HTTPS static file/directory services here: external port -> local path.
      httpsStaticPaths = {
        "8450" = "/home/yeshey/Documents/HillClimbBolsa-reports"; # HillClimbBolsa daily HTML reports
      };

      serveConfig = pkgs.writeText "skyloft-tailscale-serve.json" (
        builtins.toJSON {
          TCP = lib.mapAttrs (_: _: { HTTPS = true; }) (httpsServices // httpsStaticPaths);
          Web =
            (lib.mapAttrs' (
              port: backend:
              lib.nameValuePair "${hostname}:${port}" {
                Handlers."/".Proxy = backend;
              }
            ) httpsServices)
            // (lib.mapAttrs' (
              port: dirPath:
              lib.nameValuePair "${hostname}:${port}" {
                Handlers."/".Path = dirPath;
              }
            ) httpsStaticPaths);
        }
      );

      applyServeConfig = pkgs.writeShellScript "apply-skyloft-serve" ''
        exec ${lib.getExe config.services.tailscale.package} serve set-raw < ${serveConfig}
      '';
    in
    {
      imports = with inputs.self.modules.nixos; [
        tailscale
      ];

      networking.nftables.enable = true;

      sops.secrets."tailscale/authkey" = {
        owner = "root";
        group = "root";
        mode = "0400";
        restartUnits = [ "tailscaled-autoconnect.service" ];
      };

      services.tailscale = {
        useRoutingFeatures = "both";
        authKeyFile = config.sops.secrets."tailscale/authkey".path;
        extraUpFlags = [
          "--hostname=skyloft"
          "--advertise-exit-node"
        ];

        serve = {
          enable = true;
          configFile = serveConfig;
        };
      };

      systemd.services.tailscale-serve.serviceConfig.ExecStart =
        lib.mkForce "${applyServeConfig}";

      systemd.services.tailscaled-autoconnect = {
        unitConfig.RequiresMountsFor = config.sops.secrets."tailscale/authkey".path;
        serviceConfig = {
          TimeoutStartSec = "30s";
          Restart = "on-failure";
          RestartSec = "5s";
        };
        startLimitIntervalSec = 120;
        startLimitBurst = 10;
      };

      networking.firewall = {
        trustedInterfaces = [ config.services.tailscale.interfaceName ];
        allowedUDPPorts = [ config.services.tailscale.port ];
      };

      boot.kernel.sysctl."net.ipv4.ip_forward" = 1;
      boot.kernel.sysctl."net.ipv6.conf.all.forwarding" = 1;

      environment.systemPackages = [ pkgs.ethtool ];

      # skyloft uses NetworkManager (via plasma-minimal), not systemd-networkd.
      networking.networkmanager.dispatcherScripts = [
        {
          source = pkgs.writeShellScript "50-tailscale" ''
            if [ "$2" = "up" ]; then
              NETDEV=$(${pkgs.iproute2}/bin/ip -o route get 8.8.8.8 2>/dev/null | ${pkgs.coreutils}/bin/cut -f 5 -d " ")
              if [ -n "$NETDEV" ]; then
                ${pkgs.ethtool}/bin/ethtool -K "$NETDEV" rx-udp-gro-forwarding on rx-gro-list off
              fi
            fi
          '';
        }
      ];
    };
}