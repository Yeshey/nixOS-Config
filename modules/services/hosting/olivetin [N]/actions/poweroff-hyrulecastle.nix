{
  flake.modules.nixos.olivetin =
    { pkgs, ... }:
    let
      tailscaleIp = "100.95.244.52";

      poweroffScript = pkgs.writeShellScript "olivetin-poweroff-hyrulecastle" ''
        set -euo pipefail
        key="''${CREDENTIALS_DIRECTORY:-}/hyrulecastle-ssh-key"
        if [ ! -r "$key" ]; then
          echo "SSH credential not readable at $key" >&2
          exit 1
        fi

        echo "Requesting poweroff on hyrulecastle (${tailscaleIp})..."
        ${pkgs.openssh}/bin/ssh \
          -i "$key" \
          -o BatchMode=yes \
          -o StrictHostKeyChecking=no \
          -o UserKnownHostsFile=/dev/null \
          -o ConnectTimeout=5 \
          "root@${tailscaleIp}" \
          "systemd-run --on-active=1s --timer-property=AccuracySec=100ms systemctl poweroff"

        for _ in $(${pkgs.coreutils}/bin/seq 1 10); do
          if ! ${pkgs.iputils}/bin/ping -c 1 -W 1 "${tailscaleIp}" >/dev/null 2>&1; then
            echo "hyrulecastle is now powered off."
            exit 0
          fi
          ${pkgs.coreutils}/bin/sleep 1
        done

        echo "poweroff command sent to hyrulecastle."
      '';
    in
    {
      services.olivetin.settings.actions = [
        {
          title = "Power off {{ .CurrentEntity.name }}";
          icon = "⏻";
          shell = "${poweroffScript}";
          entity = "host";
          timeout = 20;
          saveLogs = {
            resultsDirectory = "/var/lib/olivetin/logs/results";
            outputDirectory = "/var/lib/olivetin/logs/output";
          };
          arguments = [
            {
              type = "confirmation";
              title = "Are you sure you want to power off hyrulecastle?";
            }
          ];
          triggers = [ "Refresh hyrulecastle status" ];
        }
      ];
    };
}
