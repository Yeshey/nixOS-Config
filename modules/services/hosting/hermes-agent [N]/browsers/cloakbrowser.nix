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
        alsa-lib
        at-spi2-atk
        at-spi2-core
        atk
        cairo
        cups
        dbus
        expat
        fontconfig
        freetype
        gdk-pixbuf
        glib
        gtk3
        libdrm
        libgbm
        libGL
        libpulseaudio
        libxkbcommon
        mesa
        nspr
        nss
        pango
        systemdLibs
        wayland
        libx11
        libxcb
        libxcomposite
        libxcursor
        libxdamage
        libxext
        libxfixes
        libxi
        libxrandr
        libxrender
        libxscrnsaver
        libxshmfence
        libxtst
      ];

      stealthFonts = with pkgs; [
        dejavu_fonts
        freefont_ttf
        ipafont
        liberation_ttf
        noto-fonts
        noto-fonts-cjk-sans
        noto-fonts-color-emoji
        tlwg
        unifont
        wqy_zenhei
      ];

      fontsConf = pkgs.makeFontsConf {
        fontDirectories = stealthFonts;
      };

      primaryLang =
        if ccfg.locale != null then builtins.head (lib.splitString "," ccfg.locale) else null;

      # Failover probe order matching browser-egress-proxy-client (primary -> fallback -> direct)
      # so --fingerprint-webrtc-ip matches the active exit IP at launch.
      webrtcProbeScript = lib.optionalString (ccfg.egressProxy != null && egressCfg.enable or false) ''
        if [ "$has_webrtc_ip" -eq 0 ]; then
          exit_ip=""
          ${lib.optionalString (egressCfg.primary.enable or false) ''
            exit_ip="$(${pkgs.curl}/bin/curl -4 -fsS --max-time 2 --socks5-hostname 127.0.0.1:${toString egressCfg.primary.localSocksPort} https://api.ipify.org 2>/dev/null || true)"
          ''}
          ${lib.optionalString (egressCfg.fallback.enable or false) ''
            if [ -z "$exit_ip" ]; then
              exit_ip="$(${pkgs.curl}/bin/curl -4 -fsS --max-time 2 -x http://${egressCfg.fallback.host}:${toString egressCfg.fallback.port} https://api.ipify.org 2>/dev/null || true)"
            fi
          ''}
          ${lib.optionalString (egressCfg.directFallback.enable or false) ''
            if [ -z "$exit_ip" ]; then
              exit_ip="$(${pkgs.curl}/bin/curl -4 -fsS --max-time 2 https://api.ipify.org 2>/dev/null || true)"
            fi
          ''}
          if [[ "$exit_ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
            args+=("--fingerprint-webrtc-ip=$exit_ip")
          fi
        fi
      '';

      cloakbrowserChrome = pkgs.writeShellScriptBin "cloakbrowser-chrome" ''
        set -euo pipefail

        BIN="${ccfg.dataDir}/current"
        if [ ! -x "$BIN" ]; then
          echo "cloakbrowser-chrome: binary not found at $BIN (run cloakbrowser-update.service)" >&2
          exit 1
        fi

        ${lib.optionalString (ccfg.environmentFile != null) ''
          if [ -r ${lib.escapeShellArg ccfg.environmentFile} ]; then
            set -a
            # shellcheck disable=SC1090
            . ${lib.escapeShellArg ccfg.environmentFile}
            set +a
          fi
        ''}

        export LD_LIBRARY_PATH="${lib.makeLibraryPath runtimeLibs}''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
        export FONTCONFIG_FILE="${fontsConf}"
        export CHROME_WRAPPER="cloakbrowser-chrome"

        has_fp=0
        has_platform=0
        has_no_sandbox=0
        has_tz=0
        has_locale=0
        has_lang=0
        has_webrtc_ip=0
        is_version=0
        args=()
        for arg in "$@"; do
          case "$arg" in
            --enable-automation|--enable-unsafe-swiftshader) continue ;;
            --version) is_version=1 ;;
            --fingerprint=*|--fingerprint) has_fp=1 ;;
            --fingerprint-platform=*) has_platform=1 ;;
            --fingerprint-timezone=*) has_tz=1 ;;
            --fingerprint-locale=*) has_locale=1 ;;
            --fingerprint-webrtc-ip=*) has_webrtc_ip=1 ;;
            --lang=*) has_lang=1 ;;
            --no-sandbox) has_no_sandbox=1 ;;
          esac
          args+=("$arg")
        done

        if [ "$is_version" -eq 0 ]; then
          [ "$has_no_sandbox" -eq 1 ] || args+=(--no-sandbox)
          ${lib.optionalString (ccfg.fingerprintSeed != null) ''
            [ "$has_fp" -eq 1 ] || args+=(--fingerprint=${lib.escapeShellArg ccfg.fingerprintSeed})
          ''}
          [ "$has_platform" -eq 1 ] || args+=(--fingerprint-platform=windows)
          ${lib.optionalString (ccfg.timezone != null) ''
            [ "$has_tz" -eq 1 ] || args+=(--fingerprint-timezone=${lib.escapeShellArg ccfg.timezone})
          ''}
          ${lib.optionalString (ccfg.locale != null) ''
            [ "$has_locale" -eq 1 ] || args+=(--fingerprint-locale=${lib.escapeShellArg ccfg.locale})
            [ "$has_lang" -eq 1 ] || args+=(--lang=${lib.escapeShellArg primaryLang})
          ''}
          ${webrtcProbeScript}
        fi

        exec "$BIN" "''${args[@]}"
      '';

      updateScript = pkgs.writeShellApplication {
        name = "cloakbrowser-update";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.docker
          pkgs.gnugrep
        ];
        text = ''
          set -euo pipefail

          IMAGE=${lib.escapeShellArg ccfg.image}
          CACHE_DIR=${lib.escapeShellArg "${ccfg.dataDir}/cache"}
          CURRENT_LINK=${lib.escapeShellArg "${ccfg.dataDir}/current"}
          mkdir -p "$CACHE_DIR"

          if ! docker pull "$IMAGE"; then
            if [ -x "$CURRENT_LINK" ]; then
              echo "cloakbrowser-update: docker pull failed, keeping existing binary at $CURRENT_LINK" >&2
              exit 0
            fi
            exit 1
          fi

          prev_dir=""
          if [ -L "$CURRENT_LINK" ]; then
            prev_dir="$(dirname "$(readlink -f "$CURRENT_LINK" || true)")"
          fi

          bin_in_container="$(
            docker run --rm \
              --entrypoint "" \
              ${lib.optionalString (ccfg.environmentFile != null) "--env-file ${lib.escapeShellArg ccfg.environmentFile}"} \
              -e CLOAKBROWSER_CACHE_DIR=/cache \
              -e CLOAKBROWSER_AUTO_UPDATE=true \
              -v "$CACHE_DIR:/cache" \
              "$IMAGE" \
              python -c 'from cloakbrowser.download import ensure_binary; print("BIN=" + str(ensure_binary()))' \
            | grep '^BIN=' | tail -n 1 | cut -d= -f2-
          )"

          rel="''${bin_in_container#/cache/}"
          target="$CACHE_DIR/$rel"
          test -x "$target"

          chmod -R a+rX ${lib.escapeShellArg ccfg.dataDir}
          ln -sfn "$target" "$CURRENT_LINK"

          # Keep the active build + 1 previous build; prune older unpacked Chromium dirs.
          cur_dir="$(dirname "$target")"
          for d in "$CACHE_DIR"/chromium-*; do
            [ -d "$d" ] || continue
            if [ "$d" != "$cur_dir" ] && [ "$d" != "$prev_dir" ]; then
              rm -rf -- "$d"
            fi
          done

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
          description = "Docker image used by `cloakbrowser-update` to download and verify the latest CloakBrowser binary.";
        };

        environmentFile = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "Env file containing `CLOAKBROWSER_LICENSE_KEY` (must be readable by the `hermes` user and root).";
        };

        dataDir = lib.mkOption {
          type = lib.types.str;
          default = "/var/lib/cloakbrowser";
          description = "Host directory storing cached CloakBrowser binaries (`cache/`) and the `current` symlink.";
        };

        fingerprintSeed = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = "48291";
          description = "Default fingerprint seed so Bot Screen's persistent profile keeps a consistent device identity.";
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
          description = "IANA timezone passed via `--fingerprint-timezone` so CloakBrowser matches the proxy's region.";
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
            description = "Enable a daily systemd timer to pull the latest CloakBrowser Docker image and Chromium binary.";
          };

          calendar = lib.mkOption {
            type = lib.types.str;
            default = "daily";
            description = "systemd OnCalendar schedule for CloakBrowser updates.";
          };

          randomizedDelaySec = lib.mkOption {
            type = lib.types.str;
            default = "1h";
            description = "Randomized jitter added to the CloakBrowser update timer.";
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
          after = [
            "network-online.target"
            "docker.service"
            "sops-nix.service"
          ];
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
