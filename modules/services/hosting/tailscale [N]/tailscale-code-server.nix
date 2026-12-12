{ inputs, ... }:
{
  flake.modules.nixos.tailscale-skyloft =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      tailscalePkg = config.services.tailscale.package;
      tailscaleBin = lib.getExe tailscalePkg;
      tailscaledBin = lib.getExe' tailscalePkg "tailscaled";
      jqBin = lib.getExe pkgs.jq;
      sleepBin = lib.getExe' pkgs.coreutils "sleep";

      nodeName = "code";
      hostname = "${nodeName}.tailb6874b.ts.net";
      backend = "http://127.0.0.1:2998";
      stateDir = "/var/lib/tailscale-code-server";
      socketPath = "/run/tailscale-code-server/tailscaled.sock";

      serveConfig = pkgs.writeText "code-server-tailscale-serve.json" (
        builtins.toJSON {
          TCP."443".HTTPS = true;
          Web."${hostname}:443".Handlers."/".Proxy = backend;
        }
      );

      applyServeConfig = pkgs.writeShellScript "apply-code-server-tailscale-serve" ''
        set -euo pipefail

        state=""
        unauth_checks=0
        i=0
        while [ "$i" -lt 30 ]; do
          state="$(${tailscaleBin} --socket=${socketPath} status --json 2>/dev/null | ${jqBin} -r '.BackendState // empty' || true)"
          if [ "$state" = "Running" ]; then
            break
          fi
          if [ "$state" = "NeedsLogin" ] || [ "$state" = "NoState" ]; then
            unauth_checks=$((unauth_checks + 1))
            if [ "$unauth_checks" -ge 3 ]; then
              break
            fi
          fi
          i=$((i + 1))
          ${sleepBin} 1
        done

        if [ "$state" != "Running" ]; then
          echo "tailscaled-code-server state is '$state' (not logged in yet); authenticate once with:"
          echo "  ${tailscaleBin} --socket=${socketPath} up --hostname=${nodeName} --accept-dns=false --accept-routes=false --operator=yeshey"
          exit 0
        fi

        ${tailscaleBin} --socket=${socketPath} set \
          --hostname=${nodeName} \
          --accept-dns=false \
          --accept-routes=false \
          --operator=yeshey

        exec ${tailscaleBin} --socket=${socketPath} serve set-raw < ${serveConfig}
      '';
    in
    {
      systemd.services.tailscaled-code-server = {
        description = "Tailscale node agent for code-server (userspace networking)";
        wants = [
          "network-pre.target"
          "network-online.target"
        ];
        after = [
          "network-pre.target"
          "network-online.target"
          "NetworkManager-wait-online.service"
        ];
        wantedBy = [ "multi-user.target" ];
        stopIfChanged = false;
        serviceConfig = {
          Type = "notify";
          ExecStart = lib.concatStringsSep " " [
            tailscaledBin
            "--tun=userspace-networking"
            "--statedir=${stateDir}"
            "--state=${stateDir}/tailscaled.state"
            "--socket=${socketPath}"
            "--port=0"
          ];
          Restart = "on-failure";
          RestartSec = "5s";
          RuntimeDirectory = "tailscale-code-server";
          RuntimeDirectoryMode = "0755";
          StateDirectory = "tailscale-code-server";
          StateDirectoryMode = "0700";
          CacheDirectory = "tailscale-code-server";
          CacheDirectoryMode = "0750";
        };
      };

      systemd.services.tailscale-code-server-serve = {
        description = "Tailscale Serve configuration for code-server";
        wants = [ "tailscaled-code-server.service" ];
        after = [ "tailscaled-code-server.service" ];
        wantedBy = [ "multi-user.target" ];
        restartTriggers = [ serveConfig ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = "${applyServeConfig}";
        };
      };

      environment = inputs.self.lib.mkIfPersistence config {
        persistence."/persistent".directories = [
          {
            directory = stateDir;
            mode = "0700";
          }
        ];
      };
    };
}
