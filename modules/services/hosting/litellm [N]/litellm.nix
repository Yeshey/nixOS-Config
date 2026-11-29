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
        after = [ "llama-swap.service" ];
        wants = [ "llama-swap.service" ];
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
            # ---- Local models (llama-swap / Ollama) ----
            {
              model_name = "skyloft-qwen3-6-35b-a3b";
              litellm_params = {
                model = "openai/qwen3-6-35b-a3b"; # must match the llama-swap key
                api_base = "http://127.0.0.1:9090/v1";
                api_key = "not-needed";
              };
            }
            {
              model_name = "hyrulecastle-qwen3-6-35b-a3b";
              litellm_params = {
                model = "openai/qwen3-6-35b-a3b";
                api_base = "http://hyrulecastle.tailb6874b.ts.net:9090/v1";
                api_key = "not-needed";
              };
            }
            {
              model_name = "onikao-qwen3-8-flash-next";
              litellm_params = {
                model = "openai/qwen3-8-flash-next";
                api_base = "http://onikao.tailb6874b.ts.net:9090/v1";
                api_key = "not-needed";
                timeout = 600;
                stream_timeout = 600;
                num_retries = 2;
              };
            }
            {
              model_name = "lfm3-hyrulecastle-ollama";
              litellm_params = {
                model = "ollama_chat/lfm3:latest";
                api_base = "http://hyrulecastle.tailb6874b.ts.net:11434";
                max_tokens = 14336;
                extra_body.options.num_ctx = 150528;
              };
            }
            {
              model_name = "ling3-tiny-hyrulecastle-ollama";
              litellm_params = {
                model = "ollama_chat/AntLing/Ling-3.0-tiny:q8_0";
                api_base = "http://hyrulecastle.tailb6874b.ts.net:11434";
                max_tokens = 14336;
                extra_body.options = {
                  num_ctx = 131072;
                  temperature = 1.0;
                  top_p = 0.95;
                  top_k = 20;
                };
              };
            }
            {
              model_name = "minicpm5-2b-ollama";
              litellm_params = {
                model = "ollama_chat/openbmb/minicpm5-2b";
                api_base = "http://hyrulecastle.tailb6874b.ts.net:11434";
                extra_body.options.num_ctx = 32768;
              };
            }

            # ---- Google AI Studio free tier ----
            # rpm/tpm set just under provider limits to avoid tripping them.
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