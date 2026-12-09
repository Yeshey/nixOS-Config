{
  flake.modules.nixos.anonymize =
    {
      config,
      lib,
      options,
      pkgs,
      ...
    }:
    let
      cfg = config.networking.anonymize;
      torUid = toString config.ids.uids.tor;
      transPort = 9040;
      dnsPort = 9053;
      socksPort = 9050;
      virtualAddrNet = "10.192.0.0/10";

      useBridges = cfg.bridges != [ ];
      # Snowflake bridges use WebRTC (UDP) from the tor daemon itself.
      allowTorUdp = lib.any (lib.hasPrefix "snowflake ") cfg.bridges;

      keepTailscale = (!cfg.disableTailscale) && config.services.tailscale.enable;
      tsIface = config.services.tailscale.interfaceName;
      tailscaledBin = lib.getExe' config.services.tailscale.package "tailscaled";

      anonymizeCheck = pkgs.writeShellApplication {
        name = "anonymize-check";
        runtimeInputs =
          with pkgs;
          [
            coreutils
            curl
            glibc.bin
            nftables
            systemd
          ]
          ++ lib.optional keepTailscale config.services.tailscale.package;
        text = ''
          set -euo pipefail

          echo "=== Identity ==="
          echo "Hostname: $(hostname) | TZ: $(date +%Z) ($(date -u '+%Y-%m-%d %H:%M:%S UTC'))"
          echo "IPv6 disabled (all / lo): $(cat /proc/sys/net/ipv6/conf/all/disable_ipv6) / $(cat /proc/sys/net/ipv6/conf/lo/disable_ipv6)"
          echo "resolv.conf:"
          sed 's/^/  /' /etc/resolv.conf

          echo
          echo "=== Disabled Services (expect inactive/not-found) ==="
          for svc in syncthing i2p avahi-daemon systemd-resolved systemd-timesyncd sshd fwupd${lib.optionalString cfg.disableTailscale " tailscaled"}${lib.optionalString cfg.disableBluetooth " bluetooth"}; do
            state="$(systemctl is-active "$svc" 2>/dev/null || true)"
            printf "  %-20s %s\n" "$svc:" "''${state:-inactive}"
          done

          echo
          echo "=== Core Services ==="
          echo "  tor.service:         $(systemctl is-active tor 2>/dev/null || true)"
          ${lib.optionalString keepTailscale ''
          echo "  tailscaled.service:  $(systemctl is-active tailscaled 2>/dev/null || true)"
          ts_status="$(tailscale status 2>&1 | head -n 1 || true)"
          echo "  tailscale status:    ''${ts_status:-unknown}"
          ''}

          echo
          echo "=== Tor Clearnet Exit Check ==="
          curl -fsS --max-time 25 https://check.torproject.org/api/ip || echo "  FAILED (is Tor still bootstrapping? check: journalctl -u tor -n 30)"
          echo

          echo "=== .onion Transparent Proxy Check ==="
          onion_host="duckduckgogg42xjoc72x3sjasowoarfbgcmvfimaftt6twagswzczad.onion"
          onion_ip="$(getent ahostsv4 "$onion_host" 2>/dev/null | awk '{print $1; exit}' || true)"
          if [ -n "$onion_ip" ]; then
            echo "  Mapped $onion_host -> $onion_ip"
            if curl -fsSI --max-time 30 --resolve "$onion_host:80:$onion_ip" "http://$onion_host" >/dev/null; then
              echo "  OK (.onion reachable via transparent proxy)"
            else
              echo "  FAILED (mapped to $onion_ip, but HTTP connect failed)"
            fi
          else
            echo "  FAILED (Tor DNSPort did not map .onion hostname)"
          fi

          echo
          echo "=== nftables ==="
          sudo nft list tables 2>/dev/null || echo "  (run 'sudo nft list ruleset' to inspect rules)"
        '';
      };

      torRuleset = ''
        # NAT table: transparently redirect local outbound IPv4 TCP & UDP DNS into Tor.
        table ip tor_nat {
          chain output {
            type nat hook output priority dstnat; policy accept;

            # Never redirect Tor's own outbound traffic
            meta skuid ${torUid} return

            # Redirect .onion virtual network before loopback/LAN bypasses
            ip daddr ${virtualAddrNet} meta l4proto tcp redirect to :${toString transPort}

            # Force all IPv4 UDP DNS queries into Tor's DNSPort (TCP 53 falls through to TransPort)
            udp dport 53 redirect to :${toString dnsPort}

            # Keep native loopback untouched (includes direct SOCKS5 to 127.0.0.1:${toString socksPort})
            oifname "lo" return
            ip daddr 127.0.0.0/8 return
            ${lib.optionalString keepTailscale ''
            # Allow Tailnet CGNAT (100.64.0.0/10) into ${tsIface}; tailscaled's own control/DERP
            # TCP sockets still redirect through Tor below, and all UDP is blocked by tor_filter.
            oifname "${tsIface}" ip daddr 100.64.0.0/10 return
            ''}
            ${lib.optionalString cfg.allowLan ''
            # Allow local LAN subnets without Tor redirection
            ip daddr { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16 } return
            ''}
            # Redirect all remaining outbound IPv4 TCP traffic to Tor's TransPort
            meta l4proto tcp redirect to :${toString transPort}
          }

          chain postrouting {
            type nat hook postrouting priority srcnat - 10; policy accept;

            # General fix for any app/VPN/service that queries non-loopback DNS (e.g. 8.8.8.8,
            # 100.100.100.100) or enables policy routing / src_valid_mark=1:
            # Rewrite source IP to 127.0.0.1 for all packets redirected to Tor on lo so Tor's
            # DNSPort never hits EINVAL replying to a non-loopback IP and rp_filter never drops
            # redirected loopback packets. Conntrack reverses both SNAT and DNAT automatically,
            # and SO_ORIGINAL_DST continues to return the original destination for TransPort.
            oifname "lo" ct status dnat ip daddr 127.0.0.1 ip saddr != 127.0.0.1 snat to 127.0.0.1
          }
        }

        # Filter table: fail-closed killswitch covering both IPv4 and IPv6.
        table inet tor_filter {
          chain input {
            type filter hook input priority filter; policy drop;

            ct state invalid drop
            iifname "lo" meta nfproto ipv4 accept
            iifname "lo" ip6 saddr ::1 ip6 daddr ::1 accept
            ct state established,related accept
            ${lib.optionalString keepTailscale ''
            iifname "${tsIface}" ip saddr 100.64.0.0/10 accept
            ''}
            ip protocol udp udp sport 67 udp dport 68 accept
          }

          chain forward {
            type filter hook forward priority filter; policy drop;
          }

          chain output {
            type filter hook output priority filter; policy drop;

            ct state invalid drop

            # Allow native loopback (IPv4 + ::1 IPv6 for local IPC/runtimes)
            oifname "lo" meta nfproto ipv4 accept
            oifname "lo" ip6 daddr ::1 accept

            # Immediately reject all non-loopback IPv6 so apps fall back to IPv4 without hanging
            meta nfproto ipv6 reject with icmpv6 admin-prohibited

            # Allow packets redirected by tor_nat to Tor's TransPort / DNSPort
            ct status dnat ip daddr 127.0.0.1 tcp dport ${toString transPort} accept
            ct status dnat ip daddr 127.0.0.1 udp dport ${toString dnsPort} accept
            ${lib.optionalString keepTailscale ''
            # Allow outbound Tailnet CGNAT packets only (never arbitrary internet/exit-node IPs)
            oifname "${tsIface}" ip daddr 100.64.0.0/10 accept
            ''}
            # Allow IPv4 DHCP client requests
            ip protocol udp udp sport 68 udp dport 67 accept

            # Allow ONLY the Tor daemon to reach external networks
            meta skuid ${torUid} ip protocol ${if allowTorUdp then "{ tcp, udp }" else "tcp"} accept
            ${lib.optionalString cfg.allowLan ''
            ip daddr { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16 } accept
            ''}
            # Fail-closed catch-all: reject UDP (QUIC, WebRTC, STUN, NTP), ICMP, etc.
            reject with icmpx type admin-prohibited
          }
        }
      '';
    in
    {
      options.networking.anonymize = {
        specialisationName = lib.mkOption {
          type = lib.types.str;
          default = "anonymous";
          description = "Name of the NixOS boot specialisation enforcing mandatory Tor anonymization.";
        };

        allowLan = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Allow direct RFC1918 / link-local LAN access inside the anonymous specialisation.";
        };

        disableTailscale = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = ''
            Completely disable `tailscaled` in the anonymous specialisation.
            When false (default), `tailscaled` runs with an isolated state directory
            (`/var/lib/tailscale-anon`), upstream logging disabled, MagicDNS off, and all
            control/DERP traffic routed over Tor with UDP blocked.
          '';
        };

        disableBluetooth = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Disable Bluetooth in the anonymous specialisation.";
        };

        disableLocalLlms = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = ''
            Disable local LLM servers (`llama-swap` and `ollama`) in the anonymous specialisation.
            When false (default), both stay enabled but bound strictly to `127.0.0.1`.
          '';
        };

        parentHostName = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          internal = true;
          description = "Original hostName preserved before the specialisation sets `networking.hostName = \"nixos\"`.";
        };

        randomizeHostname = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Randomize the transient kernel hostname early at boot before networking starts.";
        };

        bridges = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          example = [ "obfs4 <IP>:<PORT> <FINGERPRINT> cert=<CERT> iat-mode=0" ];
          description = "Optional Tor bridge lines (obfs4, webtunnel, snowflake, meek_lite).";
        };
      };

      config.specialisation.${cfg.specialisationName} = {
        inheritParentConfig = true;
        configuration = lib.mkMerge [
          {
            system.nixos.tags = [ cfg.specialisationName ];
            environment.systemPackages = [ anonymizeCheck ];

            # -----------------------------------------------------------------
            # 1. Tor Daemon (Transparent Proxy + DNS + Isolated SOCKS5)
            # -----------------------------------------------------------------
            services.tor = {
              enable = lib.mkForce true;
              enableGeoIP = lib.mkForce false;
              openFirewall = lib.mkForce false;
              client = {
                enable = lib.mkForce true;
                socksListenAddress = lib.mkForce {
                  addr = "127.0.0.1";
                  port = socksPort;
                  IsolateDestAddr = true;
                  KeepAliveIsolateSOCKSAuth = true;
                };
              };
              settings = {
                TransPort = lib.mkForce [
                  {
                    addr = "127.0.0.1";
                    port = transPort;
                    IsolateDestAddr = true;
                    IsolateDestPort = true;
                  }
                ];
                DNSPort = lib.mkForce [
                  {
                    addr = "127.0.0.1";
                    port = dnsPort;
                  }
                ];
                VirtualAddrNetworkIPv4 = lib.mkForce virtualAddrNet;
                AutomapHostsOnResolve = lib.mkForce true;
                AutomapHostsSuffixes = lib.mkForce [
                  ".onion"
                  ".exit"
                ];
                ClientRejectInternalAddresses = lib.mkForce true;
              }
              // lib.optionalAttrs useBridges {
                UseBridges = lib.mkForce true;
                ClientTransportPlugin = lib.mkForce "meek_lite,obfs4,snowflake,webtunnel exec ${pkgs.obfs4}/bin/lyrebird";
                Bridge = lib.mkForce cfg.bridges;
              };
            };

            # Avoid Tor-over-Tor in Tor Browser 14–16 while preserving per-site SOCKS5 isolation.
            environment.sessionVariables = {
              TOR_PROVIDER = "none";
              TOR_SKIP_LAUNCH = "1";
              TOR_SOCKS_HOST = "127.0.0.1";
              TOR_SOCKS_PORT = toString socksPort;
              TOR_NO_DISPLAY_NETWORK_SETTINGS = "1";
            };

            # -----------------------------------------------------------------
            # 2. Fail-Closed nftables Transparent Tor Proxy & Killswitch
            # -----------------------------------------------------------------
            networking.firewall.enable = lib.mkForce false;
            networking.nftables = {
              enable = lib.mkForce true;
              flushRuleset = lib.mkForce true;
              tables = lib.mkForce { };
              ruleset = lib.mkForce torRuleset;
            };

            # -----------------------------------------------------------------
            # 3. DNS, IPv6 & Kernel Hardening
            # -----------------------------------------------------------------
            networking.enableIPv6 = lib.mkForce false;
            networking.hosts."::1" = [ "localhost" ];
            networking.resolvconf.enable = lib.mkForce false;
            networking.nameservers = lib.mkForce [ "127.0.0.1" ];
            networking.search = lib.mkForce [ ];
            environment.etc."resolv.conf".text = lib.mkForce ''
              nameserver 127.0.0.1
            '';
            networking.dhcpcd.extraConfig = lib.mkAfter ''
              nohook resolv.conf
              nohook hostname
            '';

            boot.kernel.sysctl = {
              # Disable IPv6 on physical/future NICs while keeping ::1 on lo for local runtimes.
              # NixOS sorts sysctl keys lexicographically, so lo=0 applies after all=1.
              "net.ipv6.conf.all.disable_ipv6" = lib.mkForce 1;
              "net.ipv6.conf.default.disable_ipv6" = lib.mkForce 1;
              "net.ipv6.conf.lo.disable_ipv6" = lib.mkForce 0;
              # Never drop locally redirected replies on loopback even under VPN policy routing.
              "net.ipv4.conf.lo.rp_filter" = lib.mkForce 0;
              # Prevent TCP timestamp uptime / clock-skew fingerprinting.
              "net.ipv4.tcp_timestamps" = lib.mkForce 0;
              "net.ipv4.conf.all.accept_redirects" = lib.mkForce 0;
              "net.ipv4.conf.default.accept_redirects" = lib.mkForce 0;
              "net.ipv4.conf.all.send_redirects" = lib.mkForce 0;
              "net.ipv4.conf.default.send_redirects" = lib.mkForce 0;
              "net.ipv4.conf.all.accept_source_route" = lib.mkForce 0;
              "net.ipv4.conf.default.accept_source_route" = lib.mkForce 0;
              "kernel.kptr_restrict" = lib.mkForce 2;
              "kernel.dmesg_restrict" = lib.mkForce 1;
            };

            # -----------------------------------------------------------------
            # 4. Identity & Local Network Hygiene (UTC, MAC, Hostname)
            # -----------------------------------------------------------------
            time.timeZone = lib.mkForce "UTC";
            networking.hostName = lib.mkForce "nixos";
            networking.anonymize.parentHostName = lib.mkForce config.networking.hostName;

            networking.networkmanager = {
              dns = lib.mkForce "none";
              wifi = {
                scanRandMacAddress = lib.mkForce true;
                macAddress = lib.mkForce "random";
              };
              ethernet.macAddress = lib.mkForce "random";
              settings = {
                main.hostname-mode = lib.mkForce "none";
                connection = {
                  "ipv4.dhcp-send-hostname" = lib.mkForce false;
                  "connection.mdns" = lib.mkForce 0;
                  "connection.llmnr" = lib.mkForce 0;
                  "wifi.wake-on-wlan" = lib.mkForce 1;
                  "ethernet.wake-on-lan" = lib.mkForce 1;
                };
              };
            };

            systemd.services.anonymize-randomize-hostname = lib.mkIf cfg.randomizeHostname {
              description = "Randomize transient hostname before networking starts";
              wantedBy = [ "network-pre.target" ];
              before = [
                "network-pre.target"
                "NetworkManager.service"
              ];
              serviceConfig = {
                Type = "oneshot";
                ExecStart = pkgs.writeShellScript "anonymize-rand-host" ''
                  new_host="host-$(${pkgs.openssl}/bin/openssl rand -hex 4)"
                  ${pkgs.procps}/bin/sysctl -w kernel.hostname="$new_host" >/dev/null
                '';
              };
            };

            # -----------------------------------------------------------------
            # 5. Disable Identity-Leaking & Background Network Services
            # -----------------------------------------------------------------
            services.syncthing.enable = lib.mkForce false;
            services.i2p.enable = lib.mkForce false;
            services.automatic-timezoned.enable = lib.mkForce false;
            services.geoclue2.enable = lib.mkForce false;
            services.avahi.enable = lib.mkForce false;
            services.printing.enable = lib.mkForce false;
            services.openssh.enable = lib.mkForce false;
            services.fwupd.enable = lib.mkForce false;
            services.resolved.enable = lib.mkForce false;
            services.timesyncd.enable = lib.mkForce false;
            services.restic.backups = lib.mkForce { };
            services.open-webui.enable = lib.mkForce false;

            system.autoUpgrade.enable = lib.mkForce false;

            virtualisation.waydroid.enable = lib.mkForce false;
            virtualisation.docker.enable = lib.mkForce false;
            virtualisation.podman.enable = lib.mkForce false;
          }

          # Local LLMs (ollama + llama-swap): disabled or bound strictly to loopback
          (
            if cfg.disableLocalLlms then
              { services.ollama.enable = lib.mkForce false; }
            else
              {
                services.ollama.host = lib.mkForce "127.0.0.1";
                services.ollama.openFirewall = lib.mkForce false;
              }
          )

          # Tailscale: either fully disabled, or isolated to its own state directory so it
          # never auto-logs into your normal-boot account or mutates normal-boot preferences.
          (lib.mkIf cfg.disableTailscale {
            services.tailscale.enable = lib.mkForce false;
          })
          (lib.mkIf keepTailscale {
            services.tailscale = {
              disableUpstreamLogging = lib.mkForce true;
              extraSetFlags = lib.mkAfter [ "--accept-dns=false" ];
            };
            systemd.services.tailscaled = {
              after = [ "tor.service" ];
              serviceConfig = {
                StateDirectory = [
                  ""
                  "tailscale-anon"
                ];
                CacheDirectory = [
                  ""
                  "tailscale-anon"
                ];
                ExecStart = [
                  ""
                  "${tailscaledBin} --state=/var/lib/tailscale-anon/tailscaled.state --socket=/run/tailscale/tailscaled.sock --port=\${PORT} $FLAGS"
                ];
              };
            };
          })

          (lib.mkIf cfg.disableBluetooth {
            hardware.bluetooth.enable = lib.mkForce false;
            hardware.bluetooth.powerOnBoot = lib.mkForce false;
          })

          # Repo-specific optional NixOS modules
          (lib.optionalAttrs (options.system ? autoUpgradeOnShutdown) {
            system.autoUpgradeOnShutdown.enable = lib.mkForce false;
          })
          (lib.optionalAttrs (options.services ? llama-swap) (
            if cfg.disableLocalLlms then
              { services.llama-swap.enable = lib.mkForce false; }
            else
              {
                services.llama-swap.listenAddress = lib.mkForce "127.0.0.1";
                services.llama-swap.openFirewall = lib.mkForce false;
              }
          ))
          (lib.optionalAttrs (options ? my-scripts) {
            my-scripts.hostName = lib.mkForce config.networking.hostName;
          })
          (lib.optionalAttrs (options.services ? t3code) {
            services.t3code.tailscaleServe = lib.mkForce false;
          })
          (lib.optionalAttrs (options.services ? flatpak && options.services.flatpak ? update) {
            services.flatpak.update.auto.enable = lib.mkForce false;
            services.flatpak.update.onActivation = lib.mkForce false;
          })
          (lib.optionalAttrs (options ? restic-rclone-backups) {
            restic-rclone-backups.jobs = lib.mkForce { };
          })
          (lib.optionalAttrs (options ? rclone-mount-onedrive) {
            rclone-mount-onedrive = lib.mkForce { };
          })

          # Disable personal user-level background sync/mount/update daemons in Home Manager
          (lib.optionalAttrs (options ? home-manager) {
            home-manager.sharedModules = [
              (
                hmArgs:
                let
                  hmOpts = hmArgs.options;
                in
                lib.mkMerge [
                  (lib.optionalAttrs (hmOpts ? rclone-mount-onedrive) {
                    rclone-mount-onedrive = lib.mkForce { };
                  })
                  (lib.optionalAttrs (hmOpts ? restic-rclone-backups) {
                    restic-rclone-backups.jobs = lib.mkForce { };
                  })
                  (lib.optionalAttrs (hmOpts.services ? flatpak && hmOpts.services.flatpak ? update) {
                    services.flatpak.enable = lib.mkForce false;
                    services.flatpak.update.auto.enable = lib.mkForce false;
                    services.flatpak.update.onActivation = lib.mkForce false;
                  })
                ]
              )
            ];
          })
        ];
      };
    };
}
