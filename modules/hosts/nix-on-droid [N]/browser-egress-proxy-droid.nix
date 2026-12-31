{ config, inputs, ... }:
let
  sharedCfg = config.browserEgressProxy;
in
{
  flake.modules.nixOnDroid.browser-egress-proxy =
    { config, lib, pkgs, ... }:
    let
      # Symlink sshd under a distinct basename so /proc/<pid>/comm is `egress-sshd`
      # and never collides with `pgrep -x sshd` in `sshd-droid`.
      egress-sshd = pkgs.runCommand "egress-sshd" { } ''
        mkdir -p $out/bin
        ln -s ${pkgs.openssh}/bin/sshd $out/bin/egress-sshd
      '';

      port = sharedCfg.primary.sshPort;
      configPath = "ssh/browser-egress-sshd_config";
      keysDir = "/etc/ssh/browser-egress";
      hostKey = "${keysDir}/ssh_host_ed25519_key";
      authorizedKeysDir = "${keysDir}/authorized_keys.d";
      bootScriptPath = "${config.user.home}/.termux/boot/start-browser-egress-proxy";

      browser-egress-proxy-start = pkgs.writeScriptBin "browser-egress-proxy-start" ''
        #!${pkgs.runtimeShell}
        set -eu

        if [ "''${1:-}" = "--restart" ]; then
          ${pkgs.procps}/bin/pkill -x egress-sshd 2>/dev/null || true
          ${pkgs.coreutils}/bin/sleep 0.5
        elif ${pkgs.procps}/bin/pgrep -x egress-sshd >/dev/null 2>&1; then
          exit 0
        fi

        if [ ! -f "${hostKey}" ]; then
          ${pkgs.coreutils}/bin/mkdir -p "${keysDir}"
          ${pkgs.openssh}/bin/ssh-keygen -t ed25519 -f "${hostKey}" -N ""
        fi

        ${pkgs.coreutils}/bin/mkdir -p "${authorizedKeysDir}"
        ${pkgs.coreutils}/bin/install -m 600 ${inputs.self + "/id_ed_mykey.pub"} \
          "${authorizedKeysDir}/${config.user.userName}"

        command -v termux-wake-lock >/dev/null 2>&1 && termux-wake-lock >/dev/null 2>&1 || true
        exec ${egress-sshd}/bin/egress-sshd -f "/etc/${configPath}"
      '';

      termuxBootScript = pkgs.writeScript "start-browser-egress-proxy" ''
        #!/system/bin/sh
        exec "${config.build.installationDir}/bin/login" browser-egress-proxy-start
      '';
    in
    {
      home-manager.config = {
        imports = [ inputs.self.modules.homeManager.browser-egress-proxy-droid ];
      };

      environment.etc."${configPath}".text = ''
        Port ${toString port}
        HostKey ${hostKey}
        AuthorizedKeysFile ${authorizedKeysDir}/%u

        PubkeyAuthentication yes
        PasswordAuthentication no
        KbdInteractiveAuthentication no
        StrictModes no

        AllowTcpForwarding local
        PermitTTY no
        X11Forwarding no
        AllowAgentForwarding no
        PermitTunnel no
        GatewayPorts no
        ForceCommand ${pkgs.coreutils}/bin/false

        UseDNS no
        TCPKeepAlive yes
        ClientAliveInterval 15
        ClientAliveCountMax 3
      '';

      environment.packages = [
        browser-egress-proxy-start
        egress-sshd
      ];

      build.activationAfter.browserEgressProxy = ''
        $DRY_RUN_CMD mkdir $VERBOSE_ARG -p "${config.user.home}/.termux/boot"
        $DRY_RUN_CMD install $VERBOSE_ARG -m 755 "${termuxBootScript}" "${bootScriptPath}"
        $DRY_RUN_CMD ${browser-egress-proxy-start}/bin/browser-egress-proxy-start --restart
      '';
    };

  flake.modules.homeManager.browser-egress-proxy-droid =
    { pkgs, lib, ... }:
    {
      programs.zsh.initContent = lib.mkBefore ''
        ${pkgs.procps}/bin/pgrep -x egress-sshd >/dev/null 2>&1 || browser-egress-proxy-start
      '';
    };
}
