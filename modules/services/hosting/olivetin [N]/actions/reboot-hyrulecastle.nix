{
  flake.modules.nixos.olivetin =
    { pkgs, ... }:
    let
      tailscaleIp = "100.95.244.52";

      rebootScript = pkgs.writeShellScript "olivetin-reboot-hyrulecastle" ''
        set -euo pipefail
        key="''${CREDENTIALS_DIRECTORY:-}/hyrulecastle-ssh-key"
        if [ ! -r "$key" ]; then
          echo "SSH credential not readable at $key" >&2
          exit 1
        fi

        echo "Requesting reboot on hyrulecastle (${tailscaleIp})..."
        ${pkgs.openssh}/bin/ssh \
          -i "$key" \
          -o BatchMode=yes \
          -o StrictHostKeyChecking=no \
          -o UserKnownHostsFile=/dev/null \
          -o ConnectTimeout=255 \
          "root@${tailscaleIp}" \
          "systemd-run --on-active=1s --timer-property=AccuracySec=100ms systemctl reboot -i"

        for _ in $(${pkgs.coreutils}/bin/seq 1 15); do
          if ! ${pkgs.iputils}/bin/ping -c 1 -W 1 "${tailscaleIp}" >/dev/null 2>&1; then
            echo "hyrulecastle is rebooting."
            exit 0
          fi
          ${pkgs.coreutils}/bin/sleep 1
        done

        echo "reboot command sent to hyrulecastle."
      '';
    in
    {
      services.olivetin.settings.actions = [
        {
          title = "Reboot hyrulecastle";
          icon = "🔄";
          shell = "${rebootScript}";
          entity = "host";
          timeout = 255;
          saveLogs = {
            resultsDirectory = "/var/lib/olivetin/logs/results";
            outputDirectory = "/var/lib/olivetin/logs/output";
          };
          triggers = [ "Refresh hyrulecastle status" ];
        }
      ];
    };
}
