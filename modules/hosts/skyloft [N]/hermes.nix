{ inputs, ... }:
{
  flake.modules.nixos.skyloft =
    { config, ... }:
    {
      imports = [
        inputs.self.modules.nixos.hermes-agent
        inputs.self.modules.nixos.browser-egress-proxy-client
        inputs.self.modules.nixos.epic-free-games
      ];

      sops.secrets = {
        omniroute_api_key = { };
        moltbook_api_key = { };
        tavily_api_key = { };
        telegram_openclawinator_bot = { };
        telegram_moltbooker_bot = { };
        hermes_gateway_password = { };
        openrouter = { };
        gemini_api_key = { };
        groq_api_key = { };
        cerebras_key = { };
        nvidia_nim_api_key = { };
      };

      sops.templates."hermes.env" = {
        mode = "0400";
        restartUnits = [
          "hermes-moltbooker-setup.service"
          "hermes-agent.service"
        ];
        content = ''
          OMNIROUTE_API_KEY=${config.sops.placeholder.omniroute_api_key}
          MOLTBOOK_API_KEY=${config.sops.placeholder.moltbook_api_key}
          TAVILY_API_KEY=${config.sops.placeholder.tavily_api_key}
          TELEGRAM_BOT_TOKEN=${config.sops.placeholder.telegram_openclawinator_bot}
          MOLTBOOKER_TELEGRAM_BOT_TOKEN=${config.sops.placeholder.telegram_moltbooker_bot}
          OPENROUTER_API_KEY=${config.sops.placeholder.openrouter}
          GEMINI_API_KEY=${config.sops.placeholder.gemini_api_key}
          GROQ_API_KEY=${config.sops.placeholder.groq_api_key}
          CEREBRAS_API_KEY=${config.sops.placeholder.cerebras_key}
          NVIDIA_NIM_API_KEY=${config.sops.placeholder.nvidia_nim_api_key}
          HERMES_DASHBOARD_BASIC_AUTH_USERNAME=yeshey
          HERMES_DASHBOARD_BASIC_AUTH_PASSWORD=${config.sops.placeholder.hermes_gateway_password}
          HERMES_DASHBOARD_BASIC_AUTH_SECRET=${config.sops.placeholder.hermes_gateway_password}-${config.sops.placeholder.omniroute_api_key}
        '';
      };

      # Failover browser egress for Bot Screen Chromium:
      # primary oneplus-13 (SSH SOCKS5) -> fallback hyrulecastle (tinyproxy) -> direct.
      services.browser-egress-proxy-client.enable = true;

      # Served externally via Tailscale Serve (:8444 -> 127.0.0.1:9120).
      services.hermes-agent-setup = {
        environmentFile = config.sops.templates."hermes.env".path;
        publicUrl = "https://skyloft.tailb6874b.ts.net:8444";
        telegramAllowedUsers = [ "1173067555" ];
        enableBotScreen = true;
        browserEgressProxy = config.services.browser-egress-proxy-client.proxyPacUrl;
        personalBrowser = {
          enable = true;
          remoteHost = "100.95.244.52"; # hyrulecastle
        };
      };

      services.epic-free-games = {
        enable = true;
        clientControlHost = "100.95.244.52"; # hyrulecastle
        triggerBindAddress = "100.97.153.5"; # skyloft
        allowedTailscaleClients = [ "100.95.244.52" ]; # hyrulecastle
      };
    };
}
