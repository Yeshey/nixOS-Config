{ ... }:
{
  flake.modules.nixos.hermes-agent =
    {
      config,
      lib,
      ...
    }:
    let
      cfg = config.services.hermes-agent-setup;
      inContainer = config.managedContainer.enable or false;
      hostAddr = if inContainer then config.managedContainer.hostAddress else "127.0.0.1";
      selfRebuildEnabled = inContainer && (config.managedContainer.selfRebuildEnabled or false);

      containerEnvHint = ''
        You are running inside a managed NixOS container (${config.managedContainer.name or "hermes"}, shared /nix/store).
        To install packages or change container NixOS config:
          1. Edit /etc/nixos/local.nix (pkgs.*, pkgs.unstable.*, pkgs.unstable-small.*, pkgs.nur.* available).
          2. Validate: container-rebuild check
          3. Apply live: container-rebuild apply
        See /etc/nixos/README.md for details. Run `container-net-check` to inspect network/Tor status.
        Host-bridged services on ${hostAddr}: OmniRoute (:${toString cfg.omniroutePort}), Ollama (:${toString cfg.ollamaPort}), SearXNG (:${toString cfg.searxPort}).
      '';

      containerRebuildSkill = ''
        ---
        name: container-rebuild
        description: Edit /etc/nixos/local.nix and live-rebuild this NixOS container safely.
        ---

        # Container Self-Configuration

        Modify this container declaratively without rebuilding the host:

        1. Inspect `/etc/nixos/local.nix` (and `/etc/nixos/README.md` if needed).
        2. Edit `/etc/nixos/local.nix` — standard NixOS module `{ pkgs, lib, ... }: { ... }`.
           - Available package sets: `pkgs.*`, `pkgs.unstable.*`, `pkgs.unstable-small.*`, `pkgs.nur.*`.
           - Host-enforced network, DNS, IPv6, and anonymization policies cannot be overridden.
        3. Validate without switching:
           ```bash
           container-rebuild check
           ```
        4. Apply live:
           ```bash
           container-rebuild apply
           ```
        5. Troubleshoot or undo:
           - `container-rebuild diff`
           - `container-rebuild status`
           - `container-rebuild log 80`
           - `container-rebuild rollback`
      '';
    in
    {
      config = lib.mkIf (cfg.enable && inContainer) {
        services.hermes-agent-setup = {
          webappHost = lib.mkDefault "0.0.0.0";
          omnirouteHost = lib.mkDefault hostAddr;
          ollamaHost = lib.mkDefault hostAddr;
          searxHost = lib.mkDefault hostAddr;
          trustedProxies = [ hostAddr ];
          environmentHints = lib.mkIf selfRebuildEnabled (lib.mkBefore [ containerEnvHint ]);
        };

        services.hermes-agent.hermesHomeFiles = lib.mkIf selfRebuildEnabled {
          "skills/container-rebuild/SKILL.md" = containerRebuildSkill;
        };

        # Allow the Hermes gateway process (which runs under ProtectSystem=strict)
        # to edit /etc/nixos/local.nix and write /run/container-rebuild/request.
        systemd.services.hermes-agent.serviceConfig.ReadWritePaths = lib.mkIf selfRebuildEnabled [
          "/etc/nixos"
          "/run/container-rebuild"
        ];
      };
    };
}
