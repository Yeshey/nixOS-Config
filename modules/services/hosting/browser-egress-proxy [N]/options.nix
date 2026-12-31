{ lib, ... }:
{
  options.browserEgressProxy = {
    primary = {
      host = lib.mkOption {
        type = lib.types.str;
        default = "100.96.6.50";
        description = "Tailscale IPv4 address of the primary egress host (oneplus-13 phone over SSH SOCKS5).";
      };

      sshPort = lib.mkOption {
        type = lib.types.port;
        default = 8023;
        description = "TCP port of the dedicated browser-egress-proxy sshd on the primary egress host (Nix-on-Droid), separate from interactive sshd-droid on 8022.";
      };

      sshUser = lib.mkOption {
        type = lib.types.str;
        default = "nix-on-droid";
        description = "SSH username on the primary egress host.";
      };

      localSocksPort = lib.mkOption {
        type = lib.types.port;
        default = 10888;
        description = "Local loopback TCP port on clients for the SSH dynamic SOCKS5 tunnel to the primary egress host.";
      };
    };

    fallback = {
      host = lib.mkOption {
        type = lib.types.str;
        default = "100.95.244.52";
        description = "Tailscale IPv4 address of the fallback egress host serving browser-egress-proxy (hyrulecastle).";
      };

      port = lib.mkOption {
        type = lib.types.port;
        default = 8888;
        description = "Shared TCP port used by the fallback browser-egress-proxy server and its clients.";
      };
    };

    allowedClients = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ "100.97.153.5" ];
      description = "Default Tailscale IPv4 addresses allowed to connect to the fallback browser-egress-proxy server.";
    };
  };
}
