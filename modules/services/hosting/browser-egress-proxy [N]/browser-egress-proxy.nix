{ config, ... }:
let
  sharedCfg = config.browserEgressProxy;
in
{
  flake.modules.nixos.browser-egress-proxy =
    { config, lib, ... }:
    let
      cfg = config.services.browser-egress-proxy;
      tailscaleIface = config.services.tailscale.interfaceName;
    in
    {
      options.services.browser-egress-proxy = {
        enable = lib.mkEnableOption "a forwarding HTTP proxy (tinyproxy) for browsers on other hosts";

        bindAddress = lib.mkOption {
          type = lib.types.str;
          default = sharedCfg.fallback.host;
          description = "Address to listen on. Defaults to `browserEgressProxy.fallback.host`.";
        };

        port = lib.mkOption {
          type = lib.types.port;
          default = sharedCfg.fallback.port;
          description = "TCP port the proxy listens on. Defaults to `browserEgressProxy.fallback.port`.";
        };

        allowedClients = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = sharedCfg.allowedClients;
          description = "Tailscale IPv4 addresses allowed to reach the proxy. Defaults to `browserEgressProxy.allowedClients`.";
        };
      };

      config = lib.mkMerge [
        (lib.mkIf cfg.enable {
          services.tinyproxy = {
            enable = true;
            settings = {
              Listen = cfg.bindAddress;
              Port = cfg.port;
              Allow = cfg.allowedClients;
              DisableViaHeader = true;
              Timeout = 600;
            };
          };

          systemd.services.tinyproxy = {
            after = [ "tailscaled.service" ];
            wants = [ "tailscaled.service" ];
            unitConfig.StartLimitIntervalSec = 0;
            serviceConfig = {
              Restart = lib.mkForce "always";
              RestartSec = "3s";
            };
          };

          assertions = [
            {
              assertion = cfg.allowedClients != [ ];
              message = "services.browser-egress-proxy.allowedClients must list at least one Tailscale client.";
            }
            {
              assertion =
                (config.networking.firewall.enable && !config.networking.nftables.enable)
                || config.networking.nftables.enable;
              message = "services.browser-egress-proxy requires either the NixOS iptables firewall or nftables to restrict access to the proxy port.";
            }
          ];
        })

        (lib.mkIf
          (cfg.enable && config.networking.firewall.enable && !config.networking.nftables.enable)
          {
            networking.firewall.extraCommands = ''
              ${lib.concatMapStrings (client: ''
                iptables -w -I nixos-fw 1 -i ${tailscaleIface} -p tcp -d ${cfg.bindAddress} --dport ${toString cfg.port} -s ${client} -j ACCEPT
              '') cfg.allowedClients}
              iptables -w -I nixos-fw ${toString (builtins.length cfg.allowedClients + 1)} -p tcp -d ${cfg.bindAddress} --dport ${toString cfg.port} -j DROP
            '';
          }
        )

        (lib.mkIf (cfg.enable && config.networking.nftables.enable) {
          networking.nftables.tables.browser-egress-proxy = {
            family = "inet";
            content = ''
              chain input {
                type filter hook input priority filter - 5; policy accept;
                iifname "${tailscaleIface}" ip daddr ${cfg.bindAddress} tcp dport ${toString cfg.port} ip saddr { ${lib.concatStringsSep ", " cfg.allowedClients} } accept
                ip daddr ${cfg.bindAddress} tcp dport ${toString cfg.port} drop
              }
            '';
          };
        })
      ];
    };
}
