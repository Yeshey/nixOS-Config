{ ... }:
{
  flake.modules.nixos.managed-containers =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      enabledContainers = lib.filterAttrs (_: c: c.enable) config.managedContainers;
      proxyBin = "${pkgs.systemd}/lib/systemd/systemd-socket-proxyd";

      # Host -> Container bridges (exposePorts)
      exposeEntries = lib.concatLists (
        lib.mapAttrsToList (
          name: cfg:
          map (p: {
            unit = "mc-expose-${name}-${toString p.hostPort}";
            listen = "${p.hostAddress}:${toString p.hostPort}";
            target = "${cfg._internal.localAddress}:${toString p.guestPort}";
            description = "Managed container ${name} exposed port ${toString p.hostPort} -> ${toString p.guestPort}";
          }) cfg.exposePorts
        ) enabledContainers
      );

      # Container -> Host bridges (opt-in proxy for loopback-only host services)
      hostSvcEntries = lib.concatLists (
        lib.mapAttrsToList (
          name: cfg:
          map (p: {
            unit = "mc-hostsvc-${name}-${toString p.hostPort}";
            listen = "${cfg._internal.hostAddress}:${toString p.hostPort}";
            target = "${p.targetAddress}:${toString (if p.targetPort != null then p.targetPort else p.hostPort)}";
            description = "Managed container ${name} host service bridge ${toString p.hostPort}";
          }) (builtins.filter (p: p.proxy || p.targetPort != null) cfg.hostServicePorts)
        ) enabledContainers
      );

      allEntries = exposeEntries ++ hostSvcEntries;
    in
    lib.mkIf (allEntries != [ ]) {
      systemd.sockets = lib.listToAttrs (
        map (e: {
          name = e.unit;
          value = {
            description = "${e.description} (socket)";
            wantedBy = [ "sockets.target" ];
            listenStreams = [ e.listen ];
            socketConfig = {
              # Allows binding container gateway IPs (10.233.<idx>.1) before veth exists.
              FreeBind = true;
              ReusePort = true;
            };
          };
        }) allEntries
      );

      systemd.services = lib.listToAttrs (
        map (e: {
          name = e.unit;
          value = {
            description = e.description;
            requires = [ "${e.unit}.socket" ];
            after = [ "${e.unit}.socket" ];
            serviceConfig = {
              ExecStart = "${proxyBin} --exit-idle-time=infinity ${e.target}";
              DynamicUser = true;
              PrivateTmp = true;
              NoNewPrivileges = true;
              ProtectSystem = "strict";
              ProtectHome = true;
            };
          };
        }) allEntries
      );
    };
}
