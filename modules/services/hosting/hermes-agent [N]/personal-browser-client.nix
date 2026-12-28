{ ... }:
{
  flake.modules.nixos.hermes-personal-browser-client =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.services.hermes-personal-browser-client;
      proxyBin = "${pkgs.systemd}/lib/systemd/systemd-socket-proxyd";
      tailscaleIface = config.services.tailscale.interfaceName;
    in
    {
      options.services.hermes-personal-browser-client = {
        enable = lib.mkEnableOption "Expose the local Brave CDP endpoint over Tailscale for Hermes Agent";

        cdpPort = lib.mkOption {
          type = lib.types.port;
          default = 9222;
          description = "Loopback TCP port that the local Brave browser listens on for remote debugging.";
        };

        tailscaleBindAddress = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          example = "100.95.244.52";
          description = ''
            Tailscale IPv4 address on this host to bind the CDP proxy listener.
            Set this to expose the personal browser to the Hermes host over Tailscale.
          '';
        };

        allowedTailscaleClients = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          example = [ "100.97.153.5" ];
          description = ''
            Tailscale IPv4 addresses allowed to reach `tailscaleBindAddress:cdpPort`.
            Connections from every other source are dropped before the trusted-interface accept rule.
          '';
        };
      };

      config = lib.mkMerge [
        (lib.mkIf cfg.enable {
          # Launch every Brave entry point (desktop files, CLI, etc.) with remote
          # debugging enabled on loopback so Hermes can attach to the real profile.
          nixpkgs.overlays = [
            (final: prev: {
              brave = final.symlinkJoin {
                name = "brave-${prev.brave.version}-cdp";

                paths = [ prev.brave ];

                nativeBuildInputs = [ final.makeWrapper ];

                postBuild = ''
                  rm -f $out/bin/brave
                  makeWrapper ${lib.getExe prev.brave} $out/bin/brave \
                    --add-flags "--remote-debugging-port=${toString cfg.cdpPort}"

                  for desktop in ${prev.brave}/share/applications/*.desktop; do
                    name="$(basename "$desktop")"
                    if [ -e "$out/share/applications/$name" ]; then
                      rm -f "$out/share/applications/$name"
                      substitute "$desktop" "$out/share/applications/$name" \
                        --replace-fail "${prev.brave}/bin/brave" "$out/bin/brave"
                    fi
                  done
                '';
              };
            })
          ];
        })

        (lib.mkIf (cfg.enable && cfg.tailscaleBindAddress != null) {
          systemd.sockets.hermes-personal-browser-tailscale-proxy = {
            description = "Tailscale socket exposing local Brave CDP for Hermes Agent";
            wantedBy = [ "sockets.target" ];
            listenStreams = [ "${cfg.tailscaleBindAddress}:${toString cfg.cdpPort}" ];
            socketConfig = {
              # Allows binding the Tailscale IP cleanly at boot before tailscaled assigns it.
              FreeBind = true;
            };
          };

          systemd.services.hermes-personal-browser-tailscale-proxy = {
            description = "Tailscale proxy to local Brave CDP for Hermes Agent";
            requires = [ "hermes-personal-browser-tailscale-proxy.socket" ];
            after = [
              "hermes-personal-browser-tailscale-proxy.socket"
              "network.target"
            ];
            serviceConfig = {
              ExecStart = "${proxyBin} --exit-idle-time=infinity 127.0.0.1:${toString cfg.cdpPort}";
              DynamicUser = true;
              PrivateTmp = true;
              NoNewPrivileges = true;
              ProtectSystem = "strict";
              ProtectHome = true;
            };
          };

          assertions = [
            {
              assertion =
                (config.networking.firewall.enable && !config.networking.nftables.enable)
                || config.networking.nftables.enable;
              message = "services.hermes-personal-browser-client requires either the NixOS iptables firewall or nftables to restrict access to the CDP port.";
            }
            {
              assertion = cfg.allowedTailscaleClients != [ ];
              message = "services.hermes-personal-browser-client: set allowedTailscaleClients so only the Hermes host can reach the CDP port.";
            }
          ];
        })

        (lib.mkIf
          (cfg.enable
            && cfg.tailscaleBindAddress != null
            && config.networking.firewall.enable
            && !config.networking.nftables.enable
          )
          {
            # Trusted interfaces (including tailscale0) are accepted before
            # extraCommands append to nixos-fw, so insert the source restriction
            # at the front of the chain.
            networking.firewall.extraCommands = ''
              ${lib.concatMapStrings (client: ''
                iptables -w -I nixos-fw 1 -i ${tailscaleIface} -p tcp -d ${cfg.tailscaleBindAddress} --dport ${toString cfg.cdpPort} -s ${client} -j ACCEPT
              '') cfg.allowedTailscaleClients}
              iptables -w -I nixos-fw ${toString (builtins.length cfg.allowedTailscaleClients + 1)} -i ${tailscaleIface} -p tcp -d ${cfg.tailscaleBindAddress} --dport ${toString cfg.cdpPort} -j DROP
            '';
          }
        )

        (lib.mkIf (cfg.enable && cfg.tailscaleBindAddress != null && config.networking.nftables.enable) {
          networking.nftables.tables.hermes-personal-browser-client = {
            family = "inet";
            content = ''
              chain input {
                type filter hook input priority filter - 5; policy accept;
                iifname "${tailscaleIface}" ip daddr ${cfg.tailscaleBindAddress} tcp dport ${toString cfg.cdpPort} ip saddr { ${lib.concatStringsSep ", " cfg.allowedTailscaleClients} } accept
                ip daddr ${cfg.tailscaleBindAddress} tcp dport ${toString cfg.cdpPort} drop
              }
            '';
          };
        })
      ];
    };
}
