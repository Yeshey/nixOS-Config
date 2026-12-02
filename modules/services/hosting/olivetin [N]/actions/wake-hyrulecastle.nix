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

      wakeScript = pkgs.writeShellScript "olivetin-wake-hyrulecastle" ''
        set -euo pipefail
        echo "Sending Wake-on-LAN magic packets to ${wolHost}:${toString wolPort}..."
        ${pkgs.wakeonlan}/bin/wakeonlan \
          -i "${wolHost}" \
          -p "${toString wolPort}" \
          "${wifiMac}" \
          "${ethMac}"

        for _ in $(${pkgs.coreutils}/bin/seq 1 15); do
          if ${pkgs.iputils}/bin/ping -c 1 -W 1 "${tailscaleIp}" >/dev/null 2>&1; then
            echo "hyrulecastle is online!"
            exit 0
          fi
          ${pkgs.coreutils}/bin/sleep 1
        done

        echo "Magic packets sent. hyrulecastle has not answered on Tailscale yet."
      '';
    in
    {
      services.olivetin.settings.actions = [
        {
          title = "Wake {{ .CurrentEntity.name }}";
          icon = "⚡";
          shell = "${wakeScript}";
          entity = "host";
          timeout = 30;
          saveLogs = {
            resultsDirectory = "/var/lib/olivetin/logs/results";
            outputDirectory = "/var/lib/olivetin/logs/output";
          };
          triggers = [ "Refresh hyrulecastle status" ];
        }
      ];
    };
}
