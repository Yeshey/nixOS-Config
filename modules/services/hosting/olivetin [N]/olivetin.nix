{
  flake.modules.nixos.olivetin =
    { pkgs, ... }:
    let
      port = 1337;
      dataDir = "/var/lib/olivetin";
      entitiesDir = "${dataDir}/entities";
      entitiesFile = "${entitiesDir}/hosts.yaml";
      skyloftEntitiesFile = "${entitiesDir}/skyloft.yaml";
      sshKeyPath = "/home/yeshey/.ssh/id_ed25519";
      hyrulecastleIp = "100.95.244.52";

      # Write in-place (not via `mv`) because OliveTin's fsnotify watcher ignores
      # rename/CREATE events and only reloads entity files on WRITE events.
      # Only rewrite when the status actually changes (or the file is missing).
      refreshStatusScript = pkgs.writeShellScript "olivetin-refresh-hyrulecastle" ''
        set -euo pipefail
        mkdir -p "${entitiesDir}"

        if ${pkgs.iputils}/bin/ping -c 1 -W 2 "${hyrulecastleIp}" >/dev/null 2>&1; then
          status="online"
          badge="🟢 Online"
        else
          status="offline"
          badge="🔴 Offline"
        fi

        if [ -f "${entitiesFile}" ] && ${pkgs.gnugrep}/bin/grep -q "^  status: $status$" "${entitiesFile}"; then
          exit 0
        fi

        cat > "${entitiesFile}" <<EOF
        - name: hyrulecastle
          status: $status
          badge: "$badge"
        EOF
      '';

      # Trigger a fresh hyrulecastle status check only when the page is opened,
      # refreshed, or brought back to the foreground — zero background polling.
      customJs = pkgs.writeText "olivetin-custom.js" ''
        const refresh = () =>
          fetch("/webhooks?action=refresh-hyrulecastle", {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: "{}",
          }).catch(() => {});

        refresh();
        document.addEventListener("visibilitychange", () => {
          if (!document.hidden) refresh();
        });
      '';
    in
    {
      services.olivetin = {
        enable = true;
        settings = {
          ListenAddressSingleHTTPFrontend = "127.0.0.1:${toString port}";
          pageTitle = "Skyloft Control";
          defaultOnClick = "execution-dialog";
          enableCustomJs = true;

          entities = [
            {
              file = entitiesFile;
              name = "host";
              icon = "server";
              properties = [
                {
                  name = "badge";
                  title = "Status";
                }
              ];
            }
            {
              file = skyloftEntitiesFile;
              name = "skyloft";
              icon = "server";
              properties = [
                {
                  name = "badge";
                  title = "Status";
                }
              ];
            }
          ];

          actions = [
            {
              title = "Refresh hyrulecastle status";
              exec = [ "${refreshStatusScript}" ];
              hidden = true;
              execOnStartup = true;
              execOnWebhook = [
                {
                  matchQuery.action = "refresh-hyrulecastle";
                }
              ];
              timeout = 255;
            }
          ];

          dashboards = [
            {
              title = "Machines";
              contents = [
                {
                  title = "{{ .CurrentEntity.name }}";
                  type = "fieldset";
                  entity = "host";
                  contents = [
                    {
                      type = "display";
                      cssClass = "{{ .CurrentEntity.status }}";
                      title = "<strong>{{ .CurrentEntity.name }}</strong><br />{{ .CurrentEntity.badge }}";
                    }
                    { title = "Wake {{ .CurrentEntity.name }}"; }
                    { title = "Suspend {{ .CurrentEntity.name }}"; }
                    { title = "Reboot hyrulecastle"; }
                    { title = "Power off {{ .CurrentEntity.name }}"; }
                  ];
                }
                {
                  title = "{{ .CurrentEntity.name }}";
                  type = "fieldset";
                  entity = "skyloft";
                  contents = [
                    {
                      type = "display";
                      cssClass = "{{ .CurrentEntity.status }}";
                      title = "<strong>{{ .CurrentEntity.name }}</strong><br />{{ .CurrentEntity.badge }}";
                    }
                    { title = "Reboot {{ .CurrentEntity.name }}"; }
                  ];
                }
              ];
            }
          ];
        };
      };

      systemd.services.olivetin = {
        unitConfig.RequiresMountsFor = sshKeyPath;

        preStart = ''
          mkdir -p /run/olivetin/config/custom-webui "${entitiesDir}" "${dataDir}/logs/results" "${dataDir}/logs/output"
          ln -sf "${customJs}" /run/olivetin/config/custom-webui/custom.js
          rm -f "${entitiesFile}"
          ${refreshStatusScript} || true
          cat > "${skyloftEntitiesFile}" <<EOF
          - name: skyloft
            status: online
            badge: "🟢 Online"
          EOF
        '';

        serviceConfig = {
          StateDirectory = "olivetin";
          StateDirectoryMode = "0750";
          LoadCredential = [ "hyrulecastle-ssh-key:${sshKeyPath}" ];
          Nice = 10;
          IOSchedulingClass = "best-effort";
          IOSchedulingPriority = 6;
          CPUWeight = 50;
          OOMScoreAdjust = 500;
        };
      };
    };
}
