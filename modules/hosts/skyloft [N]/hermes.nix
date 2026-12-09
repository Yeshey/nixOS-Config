{ inputs, ... }:
{
  flake.modules.nixos.skyloft =
    { config, ... }:
    {
      sops.secrets = {
        omniroute_api_key = { };
        moltbook_api_key = { };
        tavily_api_key = { };
        telegram_openclawinator_bot = { };
        telegram_moltbooker_bot = { };
        openclaw_gateway_password = { };
        openrouter = { };
        gemini_api_key = { };
        groq_api_key = { };
        cerebras_key = { };
        nvidia_nim_api_key = { };
      };

      sops.templates."hermes.env" = {
        mode = "0400";
        restartUnits = [ "container@hermes.service" ];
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
          HERMES_DASHBOARD_BASIC_AUTH_PASSWORD=${config.sops.placeholder.openclaw_gateway_password}
          HERMES_DASHBOARD_BASIC_AUTH_SECRET=${config.sops.placeholder.openclaw_gateway_password}-${config.sops.placeholder.omniroute_api_key}
        '';
      };

      managedContainers.hermes = {
        subnetIndex = 1;
        anonymize = false;

        selfRebuild = {
          enable = true;
          allowedUsers = [ "hermes" ];
          pinnedInputs = [
            inputs.hermes-agent
            inputs.nix-minecraft
            inputs.nix-luanti
          ];
        };

        modules = [ inputs.self.modules.nixos.hermes-agent ];

        extraConfig = {
          services.hermes-agent-setup = {
            publicUrl = "https://skyloft.tailb6874b.ts.net:8444";
            telegramAllowedUsers = [ "1173067555" ];
          };
        };

        # Exposed on host 127.0.0.1:9120 -> served externally via Tailscale Serve (:8444).
        exposePorts = [
          {
            guestPort = 9120;
            hostPort = 9120;
          }
        ];

        # Opt-in host services bridged to 10.233.1.1:<port> inside the container.
        hostServicePorts = [
          { hostPort = 20128; } # OmniRoute
          { hostPort = 11434; } # Ollama
          { hostPort = 5564; }  # SearXNG
        ];

        persistentDirs = [ "/var/lib/hermes" ];

        bindMounts."/run/hermes-secrets/hermes.env" = {
          hostPath = config.sops.templates."hermes.env".path;
          isReadOnly = true;
        };

        extraServiceAfter = [ "sops-nix.service" ];
      };
    };
}
