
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

      # pi-models-discovery caches provider model lists indefinitely unless the
      # provider URL/auth/compat fingerprint changes. Prune llama-swap entries on
      # Home Manager activation so newly added/swapped local models show up on
      # the next `pi` startup without needing a manual `/config:model-discovery-refresh`.
      home.activation.invalidatePiLlamaSwapDiscoveryCache =
        lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          cache_file="${config.home.homeDirectory}/${config.programs.pi-coding-agent.configDir}/extensions/pi-models-discovery/cache.json"
          if [ -f "$cache_file" ]; then
            if [ -n "''${DRY_RUN:-}" ]; then
              echo "Would prune llama-swap providers from $cache_file"
            else
              tmp_file="$(${pkgs.coreutils}/bin/mktemp "${config.home.homeDirectory}/${config.programs.pi-coding-agent.configDir}/extensions/pi-models-discovery/.cache.json.XXXXXX")"
              if ${pkgs.jq}/bin/jq 'del(.providers["hc-llama-swap"], .providers["skyloft-llama-swap"])' "$cache_file" > "$tmp_file"; then
                ${pkgs.coreutils}/bin/mv "$tmp_file" "$cache_file"
              else
                ${pkgs.coreutils}/bin/rm -f "$tmp_file"
              fi
            fi
          fi
        '';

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
            "npm:pi-smart-compact"
            "npm:pi-context-tools"
            "npm:pi-loop-police"
          ];

          compaction = {
            enabled = true;
            reserveTokens = 16384;
            keepRecentTokens = 12000;
          };

          retry = {
            enabled = true;
            maxRetries = 3;
          };
        };

        models =
          let
            # Compact Inkling 2 Mini at ~49K (65536 - 16384) to avoid 48-effective-layer
            # O(N^2) prefill stalls while staying well above the ~32K summarization cliff.
            inklingLimits = {
              contextWindow = 65536;
              maxTokens = 16384;
            };
            # Match hyrulecastle RustingStrata --ctx 98304 (prevents pi-models-discovery's
            # 1M unloaded fallback from skipping compaction until server overflow).
            hcQwenLimits = {
              contextWindow = 98304;
              maxTokens = 16384;
            };
            # Cap CPU-only skyloft Qwen 3.6 to ~49K auto-compaction so prefills stay fast.
            skyloftQwenLimits = {
              contextWindow = 65536;
              maxTokens = 16384;
            };
          in
          {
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
                modelOverrides = {
                  "llama-cpp/qwen3.6-35b-a3b-iq2" = skyloftQwenLimits;
                  "llama-cpp/qwen3.6-35b-a3b-q2" = skyloftQwenLimits;
                  "qwen3-6-35b-a3b" = skyloftQwenLimits;
                };
              };
              "hc-llama-swap" = {
                name = "Hyrulecastle llama-swap";
                baseUrl = "${hostUrl "hyrulecastle" llamaSwapPort}/v1";
                api = "openai-completions";
                apiKey = "not-needed";
                discoverModels = true;
                modelOverrides = {
                  "polystrata/inkling-2-mini-q2" = inklingLimits;
                  "polystrata/inkling-2-mini-iq3" = inklingLimits;
                  "polystrata/inkling-2-mini-unbound-iq3" = inklingLimits;
                  "rustingstrata/inkling-2-mini-iq3" = inklingLimits;
                  "rustingstrata/inkling-2-mini-iq2" = inklingLimits;
                  "rustingstrata/inkling-2-mini-q2" = inklingLimits;
                  "llama-cpp/inkling-2-mini-iq3" = inklingLimits;
                  "llama-cpp/inkling-2-mini-q2" = inklingLimits;
                  "inkling-2-mini" = inklingLimits;
                  "inkling-2-mini-hq" = inklingLimits;
                  "inkling-2-mini-unbound" = inklingLimits;
                  "rustingstrata/qwen3.6-35b-a3b-q2" = hcQwenLimits;
                  "rustingstrata/qwen3.6-35b-a3b-iq2" = hcQwenLimits;
                  "qwen3-6-35b-a3b" = hcQwenLimits;
                };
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

          ## Context Management

          - Use `context_info` and `compact_context` proactively at clean
            subtask boundaries (e.g., after exploration/planning and before
            implementation) rather than waiting for mid-edit auto-compaction.
          - Put durable invariants and "do not touch" constraints in the
            project's `AGENTS.md` so they survive compaction verbatim.
        '';
      };
    };
}
