{ inputs, ... }:
{
  flake.modules.homeManager.t3code-desktop = {
    key = "flake.modules.homeManager.t3code-desktop:base";
    imports = [
      (
        { config, lib, pkgs, ... }:
        let
          cfg = config.programs.t3code-desktop;
          settingsDir = "${config.home.homeDirectory}/.t3/userdata";
          settingsFile = "${settingsDir}/desktop-settings.json";
        in
        {
          options.programs.t3code-desktop = {
            localEnvironmentEnabled = lib.mkOption {
              type = lib.types.bool;
              default = true;
              description = ''
                Whether `t3code-desktop` spawns and manages its own local T3 Code backend.
                Set to `false` when using `t3code-desktop` as a thin client connected to a
                headless `t3 serve` service.
              '';
            };
          };

          config = {
            home.packages = [ (inputs.self.lib.t3code.mkPackage pkgs) ];

            # Keep desktop-settings.json writable so t3code-desktop can still persist
            # mutable UI state like window bounds/maximized state, while enforcing
            # localEnvironmentEnabled = false for thin-client hosts.
            home.activation.t3codeDesktopSettings = lib.mkIf (!cfg.localEnvironmentEnabled) (
              lib.hm.dag.entryAfter [ "writeBoundary" ] ''
                if [ -z "''${DRY_RUN:-}" ]; then
                  mkdir -p ${lib.escapeShellArg settingsDir}
                  if [ -f ${lib.escapeShellArg settingsFile} ] && [ ! -L ${lib.escapeShellArg settingsFile} ]; then
                    current="$(${pkgs.jq}/bin/jq -r 'if has("localEnvironmentEnabled") then .localEnvironmentEnabled else "unset" end' ${lib.escapeShellArg settingsFile} 2>/dev/null || echo "invalid")"
                    if [ "$current" != "false" ]; then
                      tmp="$(mktemp ${lib.escapeShellArg "${settingsFile}.XXXXXX"})"
                      if ${pkgs.jq}/bin/jq '.localEnvironmentEnabled = false' ${lib.escapeShellArg settingsFile} > "$tmp"; then
                        mv "$tmp" ${lib.escapeShellArg settingsFile}
                      else
                        rm -f "$tmp"
                        exit 1
                      fi
                    fi
                  else
                    rm -f ${lib.escapeShellArg settingsFile}
                    printf '{"localEnvironmentEnabled":false}\n' > ${lib.escapeShellArg settingsFile}
                  fi
                else
                  echo "Would ensure localEnvironmentEnabled=false in ${settingsFile}"
                fi
              ''
            );
          };
        }
      )
    ];
  };

  flake.modules.nixos.t3code-desktop = {
    home-manager.sharedModules = [
      inputs.self.modules.homeManager.t3code-desktop
    ];
  };
}
