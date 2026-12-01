{
  flake.modules.nixos.litellm =
    { config, lib, ... }:
    let
      port = 4000;

      mkGemini = model_name: model: rpm: tpm: {
        inherit model_name;
        litellm_params = {
          model = "gemini/${model}";
          api_key = "os.environ/GEMINI_API_KEY";
          inherit rpm tpm;
        };
      };
    in
    {
      sops.secrets."gemini_api_key" = { };
      sops.secrets."litellm_master_key" = { };

      sops.templates."litellm.env" = {
        content = ''
          GEMINI_API_KEY=${config.sops.placeholder."gemini_api_key"}
          LITELLM_MASTER_KEY=${config.sops.placeholder."litellm_master_key"}
        '';
        restartUnits = [ "litellm.service" ];
      };

      users.users.litellm = { isSystemUser = true; group = "litellm"; };
      users.groups.litellm = { };

      systemd.services.litellm = {
        unitConfig.RequiresMountsFor = config.sops.templates."litellm.env".path;
        startLimitIntervalSec = 120;
        startLimitBurst = 10;
        serviceConfig = {
          User = "litellm";
          Group = "litellm";
          DynamicUser = lib.mkForce false;
          EnvironmentFile = config.sops.templates."litellm.env".path;
          Restart = "on-failure";
          RestartSec = "5s";
        };
      };

      services.litellm = {
        enable = true;
        host = "0.0.0.0";
        port = port;
        openFirewall = true;
        environment = { };

        settings = {
          model_list = [
            # ---- Google AI Studio free tier ----
            # rpm/tpm set just under provider limits to avoid tripping them.
            (mkGemini "gemini-4-hydrogen"     "gemini-4-hydrogen"       4  225000)
            (mkGemini "gemini-3.8-flash"      "gemini-3.8-flash"        4  225000)
            (mkGemini "gemini-3.7-flash"      "gemini-3.7-flash"        4  225000)
            (mkGemini "gemini-3.6-flash"      "gemini-3.6-flash"        4  225000)
            (mkGemini "gemini-3.5-flash"      "gemini-3.5-flash"        4  225000)
            (mkGemini "gemini-3.5-flash-lite" "gemini-3.5-flash-lite"  14  225000)
            (mkGemini "gemini-3.1-flash-lite" "gemini-3.1-flash-lite"  14  225000)
            (mkGemini "gemini-3-flash"        "gemini-3-flash-preview"  4  225000)
            (mkGemini "gemma-4-31b"           "gemma-4-31b-it"         29   14400)
            (mkGemini "gemma-4-26b"           "gemma-4-26b-a4b-it"     29   14400)
          ];

          router_settings = {
            optional_pre_call_checks = [ "enforce_model_rate_limits" ];
          };
        };
      };
    };
}