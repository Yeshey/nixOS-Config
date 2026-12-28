{
  flake.modules.nixos.olivetin =
    { pkgs, ... }:
    let
      skyloftEntitiesFile = "/var/lib/olivetin/entities/skyloft.yaml";

      # Immutable root helper allowed via sudoers so `olivetin` can only schedule a reboot.
      skyloftRebootHelper = pkgs.writeShellScript "olivetin-skyloft-reboot-helper" ''
        exec /run/current-system/sw/bin/systemd-run \
          --on-active=2s \
          --timer-property=AccuracySec=100ms \
          /run/current-system/sw/bin/systemctl reboot -i
      '';

      rebootSkyloftScript = pkgs.writeShellScript "olivetin-reboot-skyloft" ''
        set -euo pipefail
        echo "Scheduling reboot for skyloft..."
        cat > "${skyloftEntitiesFile}" <<EOF
        - name: skyloft
          status: offline
          badge: "🔴 Offline (rebooting)"
        EOF
        /run/wrappers/bin/sudo -n "${skyloftRebootHelper}"
        echo "skyloft will reboot in 2 seconds."
      '';
    in
    {
      services.olivetin.settings.actions = [
        {
          title = "Reboot {{ .CurrentEntity.name }}";
          icon = "🔄";
          shell = "${rebootSkyloftScript}";
          entity = "skyloft";
          timeout = 255;
          saveLogs = {
            resultsDirectory = "/var/lib/olivetin/logs/results";
            outputDirectory = "/var/lib/olivetin/logs/output";
          };
        }
      ];

      security.sudo.extraRules = [
        {
          users = [ "olivetin" ];
          commands = [
            {
              command = "${skyloftRebootHelper}";
              options = [ "NOPASSWD" ];
            }
          ];
        }
      ];
    };
}
