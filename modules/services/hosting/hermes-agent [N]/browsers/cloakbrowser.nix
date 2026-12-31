{ inputs, ... }:
{
  flake.modules.nixos.hermes-agent =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.services.hermes-agent-setup;
      ccfg = cfg.browser.cloakbrowser;
      egressCfg = config.services.browser-egress-proxy-client or { enable = false; };

      runtimeLibs = with pkgs; [
        alsa-lib at-spi2-atk at-spi2-core atk cairo cups dbus expat fontconfig
        freetype gdk-pixbuf glib gtk3 libdrm libgbm libGL libpulseaudio
        libxkbcommon mesa nspr nss pango systemdLibs wayland
        libx11 libxcb libxcomposite libxcursor libxdamage libxext libxfixes
        libxi libxrandr libxrender libxscrnsaver libxshmfence libxtst
      ];

      fontsConf = pkgs.makeFontsConf {
        fontDirectories = with pkgs; [
          dejavu_fonts freefont_ttf ipafont liberation_ttf noto-fonts
          noto-fonts-cjk-sans noto-fonts-color-emoji tlwg unifont wqy_zenhei
        ];
      };

      primaryLang =
        if ccfg.locale != null then builtins.head (lib.splitString "," ccfg.locale) else null;

      defaultFlags =
        [
          "--no-sandbox"
          "--fingerprint-platform=windows"
        ]
        ++ lib.optional (ccfg.fingerprintSeed != null) "--fingerprint=${ccfg.fingerprintSeed}"
        ++ lib.optional (ccfg.timezone != null) "--fingerprint-timezone=${ccfg.timezone}"
        ++ lib.optionals (ccfg.locale != null) [
          "--fingerprint-locale=${ccfg.locale}"
          "--lang=${primaryLang}"
        ];

      # Failover curl proxy args matching browser-egress-proxy-client (primary -> fallback -> direct).
      webrtcProbes = lib.optionals (ccfg.egressProxy != null && egressCfg.enable or false) (
        lib.optional (egressCfg.primary.enable or false)
          "--socks5-hostname 127.0.0.1:${toString egressCfg.primary.localSocksPort}"
        ++ lib.optional (egressCfg.fallback.enable or false)
          "-x http://${egressCfg.fallback.host}:${toString egressCfg.fallback.port}"
        ++ lib.optional (egressCfg.directFallback.enable or false) ""
      );

      cloakbrowserChrome = pkgs.writeShellScriptBin "cloakbrowser-chrome" ''
        set -euo pipefail

        BIN="${ccfg.dataDir}/current"
        [ -x "$BIN" ] || { echo "cloakbrowser-chrome: missing $BIN (run cloakbrowser-update.service)" >&2; exit 1; }

        ${lib.optionalString (ccfg.environmentFile != null) ''
          if [ -r ${lib.escapeShellArg ccfg.environmentFile} ]; then
            set -a; . ${lib.escapeShellArg ccfg.environmentFile}; set +a
          fi
        ''}

        export LD_LIBRARY_PATH="${lib.makeLibraryPath runtimeLibs}''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
        export FONTCONFIG_FILE="${fontsConf}"
        export CHROME_WRAPPER="cloakbrowser-chrome"

        [[ " $* " == *" --version "* ]] && exec "$BIN" "$@"

        args=(${lib.escapeShellArgs defaultFlags})

        ${lib.optionalString (webrtcProbes != [ ]) ''
          for probe in ${lib.escapeShellArgs webrtcProbes}; do
            # shellcheck disable=SC2086
            exit_ip="$(${pkgs.curl}/bin/curl -4 -fsS --max-time 2 $probe https://api.ipify.org 2>/dev/null || true)"
            if [[ "$exit_ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
              args+=("--fingerprint-webrtc-ip=$exit_ip")
              break
            fi
          done
        ''}

        for arg in "$@"; do
          case "$arg" in
            --enable-automation|--enable-unsafe-swiftshader) continue ;;
            *) args+=("$arg") ;;
          esac
        done

        exec "$BIN" "''${args[@]}"
      '';

      updateScript = pkgs.writeShellApplication {
        name = "cloakbrowser-update";
        runtimeInputs = [ pkgs.coreutils pkgs.docker pkgs.findutils pkgs.gnused ];
        text = ''
          set -euo pipefail

          IMAGE=${lib.escapeShellArg ccfg.image}
          CACHE_DIR=${lib.escapeShellArg "${ccfg.dataDir}/cache"}
          CURRENT_LINK=${lib.escapeShellArg "${ccfg.dataDir}/current"}
          mkdir -p "$CACHE_DIR"

          if ! docker pull "$IMAGE"; then
            [ -x "$CURRENT_LINK" ] && exit 0
            exit 1
          fi

          bin_in_container="$(
            docker run --rm --entrypoint "" \
              ${lib.optionalString (ccfg.environmentFile != null) "--env-file ${lib.escapeShellArg ccfg.environmentFile}"} \
              -e CLOAKBROWSER_CACHE_DIR=/cache \
              -e CLOAKBROWSER_AUTO_UPDATE=true \
              -v "$CACHE_DIR:/cache" \
              "$IMAGE" \
              python -c 'from cloakbrowser.download import ensure_binary; print("BIN=" + str(ensure_binary()))' \
            | sed -n 's/^BIN=//p' | tail -n 1
          )"

          target="$CACHE_DIR/''${bin_in_container#/cache/}"
          test -x "$target"

          chmod -R a+rX ${lib.escapeShellArg ccfg.dataDir}
          ln -sfn "$target" "$CURRENT_LINK"

          # Keep the 2 newest unpacked Chromium builds and prune older ones.
          while IFS= read -r old_dir; do
            [ -n "$old_dir" ] && rm -rf -- "$old_dir"
          done < <(
            find "$CACHE_DIR" -maxdepth 1 -mindepth 1 -type d -name 'chromium-*' -printf '%T@ %p\n' \
              | sort -rn | tail -n +3 | cut -d' ' -f2-
          )
          docker image prune -f >/dev/null 2>&1 || true
          echo "CloakBrowser ready: $target"
        '';
      };
    in
    {
      options.services.hermes-agent-setup.browser.cloakbrowser = {
        image = lib.mkOption {
          type = lib.types.str;
          default = "cloakhq/cloakbrowser:latest";
          description = "Docker image used to fetch and verify the latest CloakBrowser binary.";
        };
        environmentFile = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Env file containing `CLOAKBROWSER_LICENSE_KEY` (readable by `hermes` and root).";
        };
        dataDir = lib.mkOption {
          type = lib.types.str;
          default = "/var/lib/cloakbrowser";
          description = "Host directory for cached CloakBrowser binaries (`cache/`) and the `current` symlink.";
        };
        fingerprintSeed = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = "48291";
          description = "Default fingerprint seed so Bot Screen keeps a consistent device identity.";
        };
        egressProxy = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Proxy URL or inline `data:` PAC URL applied exclusively to CloakBrowser.";
        };
        timezone = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          example = "Europe/Lisbon";
          description = "IANA timezone passed via `--fingerprint-timezone`.";
        };
        locale = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          example = "en-US,pt-PT";
          description = "Locale or language list passed via `--fingerprint-locale` and `--lang`.";
        };
        autoUpdate = {
          enable = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = "Enable a systemd timer to auto-update the CloakBrowser image and binary.";
          };
          calendar = lib.mkOption {
            type = lib.types.str;
            default = "daily";
            description = "systemd OnCalendar schedule for CloakBrowser updates.";
          };
          randomizedDelaySec = lib.mkOption {
            type = lib.types.str;
            default = "1h";
            description = "Randomized jitter for the CloakBrowser update timer.";
          };
        };
      };

      config = lib.mkIf (cfg.enable && cfg.browser.backend == "cloakbrowser") {
        programs.nix-ld.enable = lib.mkDefault true;
        virtualisation.docker.enable = true;

        systemd.tmpfiles.rules = [
          "d ${ccfg.dataDir} 0755 root root -"
          "d ${ccfg.dataDir}/cache 0755 root root -"
        ];

        systemd.services.cloakbrowser-update = {
          description = "Download/update CloakBrowser stealth Chromium binary via Docker";
          wantedBy = [ "multi-user.target" ];
          before = [ "hermes-agent.service" ];
          after = [ "network-online.target" "docker.service" "sops-nix.service" ];
          wants = [ "network-online.target" ];
          requires = [ "docker.service" ];
          serviceConfig = {
            Type = "oneshot";
            ExecStart = lib.getExe updateScript;
          };
        };

        systemd.timers.cloakbrowser-update = lib.mkIf ccfg.autoUpdate.enable {
          description = "Periodic auto-update for CloakBrowser";
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnCalendar = ccfg.autoUpdate.calendar;
            RandomizedDelaySec = ccfg.autoUpdate.randomizedDelaySec;
            Persistent = true;
          };
        };

        services.hermes-agent-setup.browser = {
          executablePath = "${cloakbrowserChrome}/bin/cloakbrowser-chrome";
          extraArgs = lib.optional (ccfg.egressProxy != null) (
            if lib.hasPrefix "data:" ccfg.egressProxy then
              "--proxy-pac-url=${ccfg.egressProxy}"
            else
              "--proxy-server=${ccfg.egressProxy}"
          );
        };

        services.hermes-agent.extraPackages = [ cloakbrowserChrome ];

        systemd.services.hermes-agent = {
          after = [ "cloakbrowser-update.service" ];
          wants = [ "cloakbrowser-update.service" ];
        };

        environment = inputs.self.lib.mkIfPersistence config {
          persistence."/persistent".directories = [ ccfg.dataDir ];
        };
      };
    };
}
