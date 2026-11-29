
# modules/services/pi-coding-agent [Nn]/pi-coding-agent.nix
{ inputs, ... }:
{
  flake.modules.homeManager.pi-coding-agent =
    { lib, config, pkgs, ... }:
    let
      omnirouteHost = "skyloft.tailb6874b.ts.net";
      omniroutePort = 8446;
      omnirouteBaseUrl =
        "https://${omnirouteHost}:${toString omniroutePort}/v1";

      defaultModel = "auto/smart";

      piBase = pkgs.unstable.pi-coding-agent;

      piWrapped = pkgs.symlinkJoin {
        name = "pi-coding-agent-wrapped-${piBase.version}";
        paths = [ piBase ];
        inherit (piBase) meta;
        nativeBuildInputs = [ pkgs.makeWrapper ];

        postBuild = ''
          wrapProgram $out/bin/pi \
            --run 'export OMNIROUTE_API_KEY="$(cat ${config.sops.secrets."omniroute_api_key".path})"'
        '';
      };
    in
    {
      imports = [
        (inputs.home-manager-unstable + "/modules/programs/pi-coding-agent.nix")
        inputs.sops-nix.homeManagerModules.sops
      ];

      sops.secrets."tavily_api_key" = { };
      sops.secrets."omniroute_api_key" = { };

      sops.templates."pi-auth.json".content = builtins.toJSON {
        tavily = {
          type = "api_key";
          key = config.sops.placeholder."tavily_api_key";
        };
      };

      home.file."${config.programs.pi-coding-agent.configDir}/auth.json".source =
        config.lib.file.mkOutOfStoreSymlink
          (toString config.sops.templates."pi-auth.json".path);

      programs.pi-coding-agent = {
        enable = true;
        package = piWrapped;

        extraPackages = with pkgs; [
          git
          curl
          jq
          ripgrep
          fd
          nodejs
          bun
          wl-clipboard
        ];

        settings = {
          defaultProvider = "omniroute";
          defaultModel = defaultModel;
          defaultThinkingLevel = "medium";
          theme = "dark";

          packages = [
            "npm:@jmcombs/pi-tavily-search"
            "npm:pi-models-discovery"
          ];

          compaction = {
            enabled = true;
            reserveTokens = 16384;
            keepRecentTokens = 20000;
          };

          retry = {
            enabled = true;
            maxRetries = 3;
          };
        };

        models = {
          providers = {
            omniroute = {
              name = "OmniRoute";
              baseUrl = omnirouteBaseUrl;
              api = "openai-completions";
              apiKey = "$OMNIROUTE_API_KEY";
              discoverModels = true;
            };
          };
        };

        context = ''
          # Pi Coding Agent — Global Context

          You are running on a NixOS host. Prefer `nix-shell` and Nix
          tooling over ad-hoc package installs. The host's `/nix` store
          is the source of truth for available binaries.

          When interacting with local services, prefer Tailscale
          hostnames (`*.tailb6874b.ts.net`) over `localhost`.
        '';
      };
    };
}
