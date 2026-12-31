{ config, ... }:
let
  sharedCfg = config.browserEgressProxy;
in
{
  flake.modules.nixos.browser-egress-proxy-client =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.services.browser-egress-proxy-client;

      pacDirectives =
        lib.optional cfg.primary.enable "SOCKS5%20127.0.0.1:${toString cfg.primary.localSocksPort}"
        ++ lib.optional cfg.fallback.enable "PROXY%20${cfg.fallback.host}:${toString cfg.fallback.port}"
        ++ lib.optional cfg.directFallback.enable "DIRECT";

      tunnelScript = pkgs.writeShellScript "browser-egress-proxy-primary-tunnel" ''
        set -euo pipefail
        key="''${CREDENTIALS_DIRECTORY:-}/primary-ssh-key"
        trap 'exit 0' INT TERM
        while true; do
          ${pkgs.openssh}/bin/ssh \
            -F /dev/null \
            -N \
            -D 127.0.0.1:${toString cfg.primary.localSocksPort} \
            -p ${toString cfg.primary.sshPort} \
            -i "$key" \
            -o BatchMode=yes \
            -o IdentitiesOnly=yes \
            -o ExitOnForwardFailure=yes \
            -o StrictHostKeyChecking=no \
            -o UserKnownHostsFile=/dev/null \
            -o GlobalKnownHostsFile=/dev/null \
            -o ConnectTimeout=5 \
            -o ServerAliveInterval=5 \
            -o ServerAliveCountMax=2 \
            -o TCPKeepAlive=yes \
            ${lib.escapeShellArg "${cfg.primary.sshUser}@${cfg.primary.host}"} || true
          ${pkgs.coreutils}/bin/sleep 5
        done
      '';
    in
    {
      options.services.browser-egress-proxy-client = {
        enable = lib.mkEnableOption "Browser egress proxy client (primary phone SSH SOCKS5 -> fallback laptop tinyproxy -> direct)";

        proxyPacUrl = lib.mkOption {
          type = lib.types.str;
          readOnly = true;
          default =
            "data:application/x-ns-proxy-autoconfig,"
            + "function%20FindProxyForURL(u,h){return%20%22"
            + lib.concatStringsSep "%3B%20" pacDirectives
            + "%22%3B}";
          description = "Chromium `--proxy-pac-url` value implementing primary -> fallback -> direct failover.";
        };

        primary = {
          enable = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = "Use the primary egress host (oneplus-13 over SSH SOCKS5) first.";
          };

          host = lib.mkOption {
            type = lib.types.str;
            default = sharedCfg.primary.host;
          };

          sshPort = lib.mkOption {
            type = lib.types.port;
            default = sharedCfg.primary.sshPort;
          };

          sshUser = lib.mkOption {
            type = lib.types.str;
            default = sharedCfg.primary.sshUser;
          };

          sshKeyFile = lib.mkOption {
            type = lib.types.str;
            default = "/home/yeshey/.ssh/id_ed25519";
          };

          localSocksPort = lib.mkOption {
            type = lib.types.port;
            default = sharedCfg.primary.localSocksPort;
          };
        };

        fallback = {
          enable = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = "Fall back to the HTTP proxy host (hyrulecastle) when primary is unreachable.";
          };

          host = lib.mkOption {
            type = lib.types.str;
            default = sharedCfg.fallback.host;
          };

          port = lib.mkOption {
            type = lib.types.port;
            default = sharedCfg.fallback.port;
          };
        };

        directFallback.enable = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Fall back to direct egress (no proxy) when both primary and fallback are unavailable.";
        };
      };

      config = lib.mkIf cfg.enable {
        assertions = [
          {
            assertion = pacDirectives != [ ];
            message = "services.browser-egress-proxy-client requires at least one of primary, fallback, or directFallback.";
          }
          {
            assertion = (!cfg.primary.enable) || (cfg.primary.sshKeyFile != "");
            message = "services.browser-egress-proxy-client.primary.sshKeyFile must be set when primary.enable is true.";
          }
        ];

        systemd.services.browser-egress-proxy-primary-tunnel = lib.mkIf cfg.primary.enable {
          description = "SSH SOCKS5 egress tunnel to primary host (${cfg.primary.host}:${toString cfg.primary.sshPort})";
          wantedBy = [ "multi-user.target" ];
          after = [
            "network-online.target"
            "tailscaled.service"
          ];
          wants = [ "network-online.target" ];
          unitConfig = {
            RequiresMountsFor = cfg.primary.sshKeyFile;
            StartLimitIntervalSec = 0;
          };
          serviceConfig = {
            ExecStart = "${tunnelScript}";
            Restart = "always";
            RestartSec = "5s";
            DynamicUser = true;
            LoadCredential = [ "primary-ssh-key:${cfg.primary.sshKeyFile}" ];
            PrivateTmp = true;
            NoNewPrivileges = true;
            ProtectSystem = "strict";
            ProtectHome = true;
          };
        };
      };
    };
}
