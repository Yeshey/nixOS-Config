
# modules/services/pi-coding-agent [Nn]/pi-coding-agent.nix
{ inputs, ... }:
{
  flake.modules.homeManager.pi-coding-agent =
    { lib, config, osConfig ? { }, pkgs, ... }:
    let
      tailnet = "tailb6874b.ts.net";
      hostName = osConfig.networking.hostName or "";
      hasLocalLitellm = osConfig.services.litellm.enable or false;

      hostUrl = host: port:
        if hostName == host then
          "http://127.0.0.1:${toString port}"
        else
          "http://${host}.${tailnet}:${toString port}";

      omnirouteHost = "skyloft.${tailnet}";
      omniroutePort = 8446;
      omnirouteBaseUrl =
        "https://${omnirouteHost}:${toString omniroutePort}/v1";

      litellmPort = 4000; # must match modules/services/hosting/litellm [N]/litellm.nix
      litellmBaseUrl =
        if hasLocalLitellm then
          "http://127.0.0.1:${toString litellmPort}/v1"
        else
          "http://skyloft.${tailnet}:${toString litellmPort}/v1";

      ollamaPort = 11434;
      llamaSwapPort = 9090;

      defaultModel = "auto/smart";

      piBase = pkgs.unstable.pi-coding-agent;

      piWrapped = pkgs.symlinkJoin {
        name = "pi-coding-agent-wrapped-${piBase.version}";
        paths = [ piBase ];
        inherit (piBase) meta;
        nativeBuildInputs = [ pkgs.makeWrapper ];

        postBuild = ''
          wrapProgram $out/bin/pi \
            --run 'export OMNIROUTE_API_KEY="$(cat ${config.sops.secrets."omniroute_api_key".path})"' \
            --run 'export LITELLM_MASTER_KEY="$(cat ${config.sops.secrets."litellm_master_key".path})"'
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
      sops.secrets."litellm_master_key" = { };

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
            litellm = {
              name = "LiteLLM";
              baseUrl = litellmBaseUrl;
              api = "openai-completions";
              apiKey = "$LITELLM_MASTER_KEY";
              discoverModels = true;
            };
            "skyloft-ollama" = {
              name = "Skyloft Ollama";
              baseUrl = "${hostUrl "skyloft" ollamaPort}/v1";
              api = "openai-completions";
              apiKey = "ollama";
              discoverModels = true;
            };
            "hyrulecastle-ollama" = {
              name = "Hyrulecastle Ollama";
              baseUrl = "${hostUrl "hyrulecastle" ollamaPort}/v1";
              api = "openai-completions";
              apiKey = "ollama";
              discoverModels = true;
            };
            "skyloft-llama-swap" = {
              name = "Skyloft llama-swap";
              baseUrl = "${hostUrl "skyloft" llamaSwapPort}/v1";
              api = "openai-completions";
              apiKey = "not-needed";
              discoverModels = true;
            };
            "hc-llama-swap" = {
              name = "Hyrulecastle llama-swap";
              baseUrl = "${hostUrl "hyrulecastle" llamaSwapPort}/v1";
              api = "openai-completions";
              apiKey = "not-needed";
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
