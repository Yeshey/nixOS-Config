{ inputs, ... }:
{
  flake.modules.nixos.strata =
    { config, lib, pkgs, ... }:
    let
      # Official Strata release. The control bundle carries setup.py and a bundled
      # Python; the Inkling engine itself is a separate component that setup fetches
      # from the signed update feed on first run.
      release = "v0.2.23";
      controlVersion = "0.1.70";

      stateDir = "/var/lib/strata";
      terminalDir = "${stateDir}/terminal/${controlVersion}";
      installDir = "${stateDir}/install";
      dataDir = "${stateDir}/data";
      modelsDir = "${dataDir}/models";

      family = "inkling-2-mini";
      model = "SQ-10";
      context = 8192;
      host = "0.0.0.0";
      port = 9080;

      configPath = "${installDir}/strata-inkling-2-mini-sq-10.json";
      apiKeySecret = "my-strata-api-key";
      keyPath = config.sops.secrets.${apiKeySecret}.path;

      allowedHosts = [
        "hyrulecastle.tailb6874b.ts.net"
        "hyrulecastle.tailb6874b.ts.net:9080"
        "hyrulecastle"
        "100.95.244.52"
        "127.0.0.1"
        "localhost"
      ];

      controlSrc = pkgs.fetchurl {
        url = "https://github.com/Niko1221/Strata/releases/download/${release}/strata-control-${controlVersion}-linux-x86_64.tar.gz";
        hash = "sha256-842FvVvRk5OAjivQx4Z+NMT+2WgGU3HXfzfBHEUe62o=";
      };

      controlBundle = pkgs.runCommandLocal "strata-control-${controlVersion}" {
        nativeBuildInputs = [ pkgs.gnutar ];
      } ''
        mkdir -p $out/share/strata-control
        tar -xzf ${controlSrc} -C $out/share/strata-control
      '';

      # Shared environment for setup and serve. The engine is a prebuilt, non-Nix
      # binary, so nix-ld resolves the system libraries and this is where NixOS
      # keeps the NVIDIA driver's libcuda/libnvidia-ml.
      strataEnv = {
        HOME = stateDir;
        XDG_DATA_HOME = "${stateDir}/.local/share";
        XDG_STATE_HOME = "${stateDir}/.local/state";
        XDG_CONFIG_HOME = "${stateDir}/.config";
        XDG_CACHE_HOME = "${stateDir}/.cache";
        LD_LIBRARY_PATH = "/run/opengl-driver/lib";
      };

      servicePath = [
        pkgs.coreutils
        pkgs.diffutils
        pkgs.findutils
        pkgs.gnugrep
        pkgs.gnused
        config.hardware.nvidia.package.bin
      ];
    in
    {
      users.groups.strata = { };
      users.users.strata = {
        isSystemUser = true;
        group = "strata";
        home = stateDir;
        extraGroups = [
          "video"
          "render"
        ];
      };

      sops.secrets.${apiKeySecret} = {
        owner = "root";
        mode = "0400";
        restartUnits = [ "strata.service" ];
      };

      # Unpack the pinned terminal bundle into a stable, writable place. Setup writes
      # the bundle's path into the run config as "cwd", so it must not be the store.
      systemd.services.strata-install-bundle = {
        description = "Install the pinned Strata terminal bundle";
        wantedBy = [ "multi-user.target" ];
        before = [
          "strata-setup.service"
          "strata.service"
        ];
        path = servicePath;
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          User = "strata";
          Group = "strata";
          StateDirectory = "strata";
          UMask = "0022";
        };
        script = ''
          set -eu
          src=${lib.escapeShellArg "${controlBundle}/share/strata-control"}
          dst=${lib.escapeShellArg terminalDir}
          if [ ! -e "$dst/BUNDLE.json" ] || ! cmp -s "$src/BUNDLE.json" "$dst/BUNDLE.json"; then
            rm -rf "$dst"
            mkdir -p "$(dirname "$dst")"
            cp -r "$src" "$dst"
            chmod -R u+w "$dst"
          fi
        '';
      };

      # First-run setup: fetches the Inkling engine component and the ~10.5 GB model.
      # Deliberately not enabled: it is a one-time, long download. Run it with
      #   systemctl start strata-setup
      # It is skipped once the run config exists.
      systemd.services.strata-setup = {
        description = "Strata first-run setup (engine + model download)";
        after = [
          "network-online.target"
          "strata-install-bundle.service"
        ];
        wants = [ "network-online.target" ];
        requires = [ "strata-install-bundle.service" ];
        unitConfig.ConditionPathExists = "!${configPath}";
        path = servicePath;
        environment = strataEnv // {
          STRATA_CONTROL_INSTALL = "1";
          STRATA_INSTALL_DIR = installDir;
        };
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          User = "strata";
          Group = "strata";
          StateDirectory = "strata";
          WorkingDirectory = terminalDir;
          TimeoutStartSec = "0";
          UMask = "0022";
        };
        script = ''
          set -eu
          ${terminalDir}/python/bin/python3 ${terminalDir}/setup.py \
            --setup \
            --family ${family} \
            --model ${model} \
            --context ${toString context} \
            --vision no \
            --kv fp8 \
            --data-dir ${dataDir} \
            --models-dir ${modelsDir} \
            --host 127.0.0.1 \
            --port ${toString port} \
            --no-start \
            --yes
          # `strata serve` forwards neither --lazy nor --idle-unload, but the server
          # reads both from the run config. Keep the model out of RAM/VRAM until the
          # first request, then unload it after five idle minutes.
          ${pkgs.jq}/bin/jq '.lazy_load = true | .idle_unload_s = 300' \
            ${configPath} > ${configPath}.tmp
          mv ${configPath}.tmp ${configPath}
        '';
      };

      # The server starts at boot, but with lazy_load it does not touch the model
      # until the first request. If setup has not run yet the unit is skipped.
      systemd.services.strata = {
        description = "Strata inference server (Inkling-2-Mini SQ-10)";
        wantedBy = [ "multi-user.target" ];
        after = [
          "network-online.target"
          "strata-install-bundle.service"
          "sops-install-secrets.service"
        ];
        wants = [ "network-online.target" ];
        requires = [ "strata-install-bundle.service" ];
        unitConfig.ConditionPathExists = configPath;
        path = servicePath;
        environment = strataEnv // {
          STRATA_ALLOWED_HOSTS = lib.concatStringsSep "," allowedHosts;
        };
        serviceConfig = {
          Type = "simple";
          User = "strata";
          Group = "strata";
          StateDirectory = "strata";
          WorkingDirectory = terminalDir;
          Restart = "on-failure";
          RestartSec = 10;
          TimeoutStopSec = 60;
          LoadCredential = "apikey:${keyPath}";
        };
        script = ''
          export STRATA_API_KEY="$(cat "$CREDENTIALS_DIRECTORY/apikey")"
          exec ${terminalDir}/bin/strata serve \
            --config ${configPath} \
            --host ${host} \
            --port ${toString port}
        '';
      };
    };
}
