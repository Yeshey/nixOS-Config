# **OwnTracks mobile app (Android / iOS):**
# - **Mode:** `HTTP`
# - **URL:** `https://skyloft.tailb6874b.ts.net:8449/pub`
# - **Username / Device ID / Tracker ID:** e.g. `yeshey` / `phone` / `ye` (sent via `X-Limit-U` / `X-Limit-D` headers)
# - **Password / Authentication:** leave blank (protected at the network layer by Tailscale; never expose this port via Tailscale Funnel)

{
  flake.modules.nixos.owntracks =
    { pkgs, lib, ... }:
    let
      port = 8083;
      httpsPort = 8449;
      hostname = "skyloft.tailb6874b.ts.net";
      storageDir = "/var/lib/owntracks";

      # Overlay the modern Vue.js OwnTracks Frontend SPA onto the Recorder's
      # built-in htdocs so `/` serves the frontend while keeping `/api/0/*`,
      # `/ws`, `/pub`, `/view/*`, `/static/*`, and `/utils/*` on one listener.
      docroot = pkgs.runCommand "owntracks-docroot" { } ''
        mkdir -p "$out"
        cp -rs ${pkgs.owntracks-recorder}/htdocs/* "$out/"
        chmod -R u+w "$out"
        cp -rsf ${pkgs.owntracks-frontend}/share/owntracks-frontend/* "$out/"
      '';
    in
    {
      users.users.owntracks = {
        isSystemUser = true;
        group = "owntracks";
      };
      users.groups.owntracks = { };

      systemd.services.owntracks-recorder = {
        description = "OwnTracks Recorder (HTTP mode + Web Frontend)";
        wantedBy = [ "multi-user.target" ];
        after = [ "network-online.target" ];
        wants = [ "network-online.target" ];

        environment = {
          # Disable MQTT (`0`) — phone publishes via HTTP POST to `/pub` over Tailscale.
          OTR_PORT = "0";
          OTR_STORAGEDIR = storageDir;
          OTR_HTTPHOST = "127.0.0.1";
          OTR_HTTPPORT = toString port;
          OTR_HTTPPREFIX = "https://${hostname}:${toString httpsPort}";
        };

        serviceConfig = {
          User = "owntracks";
          Group = "owntracks";
          StateDirectory = "owntracks";
          StateDirectoryMode = "0750";

          ExecStartPre = "${lib.getExe pkgs.owntracks-recorder} --initialize --storage ${storageDir}";
          ExecStart = lib.concatStringsSep " " [
            (lib.getExe pkgs.owntracks-recorder)
            "--storage ${storageDir}"
            "--http-host 127.0.0.1"
            "--http-port ${toString port}"
            "--doc-root ${docroot}"
            "--viewsdir ${pkgs.owntracks-recorder}/htdocs/views"
          ];

          Restart = "on-failure";
          RestartSec = "5s";

          NoNewPrivileges = true;
          PrivateTmp = true;
          PrivateDevices = true;
          ProtectSystem = "strict";
          ProtectHome = true;
          ProtectKernelTunables = true;
          ProtectKernelModules = true;
          ProtectControlGroups = true;
          RestrictSUIDSGID = true;
          LockPersonality = true;
        };
      };

      # Exposes `ocat` CLI for inspecting/exporting stored tracks (GPX/GeoJSON/CSV).
      environment.systemPackages = [ pkgs.owntracks-recorder ];
    };
}
