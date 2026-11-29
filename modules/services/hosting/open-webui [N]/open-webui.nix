{ inputs, ... }:
{
  flake.modules.nixos.open-webui =
    { pkgs, config, lib, ... }:
    let
      port = 11111;
      searxPort = 5564;
      litellmPort = 4000; # must match modules/services/hosting/litellm [N]/litellm.nix
      omnirouteLocalPort = 8446; # must match modules/services/hosting/omniroute [N]/omniroute.nix
      ollamaPort = 11434;
      llamaSwapPort = 9090;
      hostName = config.networking.hostName;

      hostUrl = host: p:
        if hostName == host then
          "http://127.0.0.1:${toString p}"
        else
          "http://${host}.tailb6874b.ts.net:${toString p}";

      ollamaEndpoints = [
        { url = hostUrl "skyloft" ollamaPort; prefix = "skyloft-ollama/"; }
        { url = hostUrl "hyrulecastle" ollamaPort; prefix = "hyrulecastle-ollama/"; }
      ];

      openaiEndpoints = [
        { url = "http://localhost:${toString litellmPort}/v1"; key = config.sops.placeholder."litellm_master_key"; prefix = "mylitellmAPI/"; }
        { url = "https://integrate.api.nvidia.com/v1"; key = config.sops.placeholder."nvidia_nim_api_key"; prefix = "nvidiaAPI/"; }
        { url = "https://openrouter.ai/api/v1"; key = config.sops.placeholder."openrouter"; prefix = "openrouterAPI/"; }
        { url = "https://opencode.ai/zen/v1"; key = config.sops.placeholder."opencode_key"; prefix = "opencodeAPI/"; }
        { url = "https://api.groq.com/openai/v1"; key = config.sops.placeholder."groq_api_key"; prefix = "groqAPI/"; }
        { url = "https://ai-gateway.vercel.sh/v1"; key = config.sops.placeholder."vercel_key"; prefix = "vercelAPI/"; }
        { url = "https://api.cerebras.ai/v1"; key = config.sops.placeholder."cerebras_key"; prefix = "cerebrasAPI/"; }
        { url = "https://api.iaedu.pt/agent-chat//api/v1/agent/cmor5objoex9gfp01vm7p95jh/stream"; key = config.sops.placeholder."iaedu_api_key"; prefix = "iaeduAPI/"; }
        { url = "https://skyloft.tailb6874b.ts.net:${toString omnirouteLocalPort}/v1"; key = config.sops.placeholder."omniroute_api_key"; prefix = "omnirouteAPI/"; }
        { url = "${hostUrl "skyloft" llamaSwapPort}/v1"; key = "not-needed"; prefix = "skyloft-llama-swap/"; }
        { url = "${hostUrl "hyrulecastle" llamaSwapPort}/v1"; key = "not-needed"; prefix = "hc-llama-swap/"; }
      ];

      mkApiConfigs = endpoints:
        builtins.toJSON (
          lib.listToAttrs (
            lib.imap0 (i: e: lib.nameValuePair (toString i) { prefix_id = e.prefix; }) endpoints
          )
        );
    in
    {
      imports = [
        inputs.self.modules.nixos.ollama
        inputs.self.modules.nixos.litellm
      ];

      networking.firewall.trustedInterfaces = [ "tailscale0" ];

      sops.secrets."nvidia_nim_api_key" = { };
      sops.secrets."openrouter" = { };
      sops.secrets."opencode_key" = { };
      sops.secrets."groq_api_key" = { };
      sops.secrets."vercel_key" = { };
      sops.secrets."cerebras_key" = { };
      sops.secrets."tavily_api_key" = { };
      sops.secrets."exa_api_key" = { };
      sops.secrets."iaedu_api_key" = { };
      sops.secrets."omniroute_api_key" = { };
      sops.secrets."moltbook_api_key" = { };

      sops.templates."open-webui.env" = {
        content = ''
          OPENAI_API_KEYS=${lib.concatMapStringsSep ";" (e: e.key) openaiEndpoints}
          MOLTBOOK_API_KEY=${config.sops.placeholder."moltbook_api_key"}
        '';
        restartUnits = [ "open-webui.service" ];
      };

      sops.templates."searx_env" = {
        content = ''
          TAVILY_API_KEY=${config.sops.placeholder."tavily_api_key"}
          EXA_API_KEY=${config.sops.placeholder."exa_api_key"}
        '';
        restartUnits = [ "open-webui.service" ];
      };

      systemd.services.open-webui = {
        serviceConfig.EnvironmentFile = [
          config.sops.templates."searx_env".path
          config.sops.templates."open-webui.env".path
        ];
        unitConfig.RequiresMountsFor = [
          config.sops.templates."searx_env".path
          config.sops.templates."open-webui.env".path
        ];
        serviceConfig.Restart = "on-failure";
        serviceConfig.RestartSec = "5s";
        startLimitIntervalSec = 120;
        startLimitBurst = 10;
      };

      services.open-webui = {
        package = pkgs.open-webui;
        enable = true;
        openFirewall = true;
        port = port;
        host = "0.0.0.0";
        environment = {
          GLOBAL_LOG_LEVEL = "DEBUG";
          ENABLE_WEB_SEARCH = "true";
          WEB_SEARCH_ENGINE = "exa";
          WEB_SEARCH_RESULT_COUNT = "1";
          WEB_SEARCH_CONCURRENT_REQUESTS = "1";
          ENABLE_PERSISTENT_CONFIG = "false";
          ENABLE_FOLLOW_UP_GENERATION = "false";
          ENABLE_TAGS_GENERATION = "false";
          ENABLE_TITLE_GENERATION = "false";

          # --- Trim the built-in tool surface
          # ENABLE_AUTOMATIONS = "False";
          ENABLE_CALENDAR    = "False";
          ENABLE_NOTES       = "False";

          # Host-aware Ollama backends: loopback on the current host, Tailscale for peers.
          # DEFAULT_MODEL_PARAMS = ''{"num_ctx": 32768}'';
          OLLAMA_BASE_URLS = lib.concatMapStringsSep ";" (e: e.url) ollamaEndpoints;
          OLLAMA_API_CONFIGS = mkApiConfigs ollamaEndpoints;

          OPENAI_API_BASE_URLS = lib.concatMapStringsSep ";" (e: e.url) openaiEndpoints;
          OPENAI_API_CONFIGS = mkApiConfigs openaiEndpoints;

          WEBUI_AUTH = "False";
        };
      };

      networking.firewall.interfaces.ap0.allowedTCPPorts = [ port searxPort ];

      environment.systemPackages =
        let
          open-webui-desktop = pkgs.makeDesktopItem {
            name = "Ollama open WebUI";
            desktopName = "Ollama open WebUI";
            genericName = "Ollama open WebUI";
            exec = ''brave "http://localhost:${toString port}/?web-search=true"'';
            icon = pkgs.fetchurl {
              url = "https://raw.githubusercontent.com/open-webui/open-webui/main/static/favicon.png";
              sha256 = "sha256-Vpij45UT57YwTslsMJNzqzrw9w/nlCk0Yd45WpTeqmU=";
            };
            categories = [ "GTK" "X-WebApps" ];
            mimeTypes = [ "text/html" "text/xml" "application/xhtml_xml" ];
          };
        in
        [ pkgs.xdg-utils open-webui-desktop pkgs.oterm ];
    };
}