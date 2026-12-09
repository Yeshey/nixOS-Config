{
  flake.modules.nixos.olivetin =
    { pkgs, ... }:
    let
      tailscaleIp = "100.95.244.52";
      # Vodafone home public IPv4 & forwarded UDP WoL port (swap for DDNS later if needed)
      wolHost = "148.63.84.60";
      wolPort = 9009;
      wifiMac = "f8:ac:65:55:f6:c2"; # wlp0s20f3 (WoWLAN)
      ethMac = "00:2b:67:95:09:b0";  # enp7s0 (wired WoL)
      waitSeconds = 90;
      retryPacketAt = 20;

      wakeScript = pkgs.writeShellScript "olivetin-wake-hyrulecastle" ''
        set -euo pipefail

        send_wol() {
          ${pkgs.wakeonlan}/bin/wakeonlan \
            -i "${wolHost}" \
            -p "${toString wolPort}" \
            "${wifiMac}" \
            "${ethMac}"
        }

        SECONDS=0
        resent=0
        echo "Sending Wake-on-LAN magic packets to ${wolHost}:${toString wolPort}..."
        send_wol

        while (( SECONDS < ${toString waitSeconds} )); do
          if ${pkgs.iputils}/bin/ping -c 1 -W 1 "${tailscaleIp}" >/dev/null 2>&1; then
            echo "hyrulecastle is online! (''${SECONDS}s)"
            exit 0
          fi

          if (( resent == 0 && SECONDS >= ${toString retryPacketAt} )); then
            echo "No answer after ''${SECONDS}s; resending Wake-on-LAN magic packets..."
            send_wol
            resent=1
          fi

          ${pkgs.coreutils}/bin/sleep 1
        done

        echo "hyrulecastle did not answer on Tailscale within ${toString waitSeconds}s." >&2
        exit 1
      '';
    in
    {
      services.olivetin.settings.actions = [
        {
          title = "Wake {{ .CurrentEntity.name }}";
          icon = "⚡";
          shell = "${wakeScript}";
          entity = "host";
          timeout = waitSeconds + 20;
          saveLogs = {
            resultsDirectory = "/var/lib/olivetin/logs/results";
            outputDirectory = "/var/lib/olivetin/logs/output";
          };
          triggers = [ "Refresh hyrulecastle status" ];
        }
      ];
    };
}
