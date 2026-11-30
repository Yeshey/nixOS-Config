# To approve:
# sudo nixos-container run openclaw -- su - openclaw -c 'openclaw devices approve <session-ID>'
# restart container:
# sudo systemctl restart container@openclaw

{ inputs, ... }:
{
  flake.modules.homeManager.openclaw =
    { config, lib, pkgs, ... }:
    let
      stateDir = "${config.home.homeDirectory}/.openclaw";
      workspace = name: "${stateDir}/workspaces/${name}";
      openclawPkgs = import inputs.nix-openclaw.inputs.nixpkgs {
        system = pkgs.stdenv.hostPlatform.system;
        overlays = [ inputs.nix-openclaw.overlays.default ];
      };
      agents = {
        orchestrator = import ./_agents/orchestrator.nix;
        planner = import ./_agents/planner.nix;
        worker = import ./_agents/worker.nix;
        reviewer = import ./_agents/reviewer.nix;
        fixer = import ./_agents/fixer.nix;
        moltbooker = import ./_agents/moltbooker.nix;
      };

      # Every subdirectory containing a SKILL.md is a skill. Discovered, not listed.
      mkSkillDefinitions = dir:
        lib.mapAttrsToList
          (name: _: { inherit name; mode = "copy"; source = "${dir}/${name}"; })
          (lib.filterAttrs
            (name: type:
              type == "directory"
              && builtins.pathExists "${dir}/${name}/SKILL.md")
            (builtins.readDir dir));
      skillDefinitions =
        mkSkillDefinitions ./skills
        ++ mkSkillDefinitions ./_playground/skills;

      secretRef = provider: {
        source = "file";
        inherit provider;
        id = "value";
      };

      mkModel = id: {
        inherit id;
        name = id;
        reasoning = false;
        input = [ "text" ];
        contextWindow = 128000;
        maxTokens = 8192;
      };

      omnirouteModelIds = lib.unique (
        [
          "auto/best-chat"
          "auto/smart"
        ]
        ++ lib.mapAttrsToList (_: a: a.model) agents
      );

      # LiteLLM fronts Google AI Studio (Gemini / Gemma) with RPM/TPM rate limits.
      litellmModelIds = [
        "gemini-3.8-flash"
        "gemini-3.7-flash"
        "gemini-3.6-flash"
        "gemini-3.5-flash"
        "gemini-3.5-flash-lite"
        "gemini-3.1-flash-lite"
        "gemini-3-flash"
        "gemma-4-31b"
        "gemma-4-26b"
      ];
      openclawPackage = openclawPkgs.openclaw-gateway;

      # OpenClaw refuses `doctor --fix` when OPENCLAW_NIX_MODE=1 even for SQLite
      # schema upgrades required after package updates. Run it once per package
      # store path before the gateway starts, using a temporary writable copy of
      # openclaw.json so the Home Manager symlink is never modified.
      migrateScript = pkgs.writeShellApplication {
        name = "openclaw-migrate";
        runtimeInputs = [ openclawPackage pkgs.coreutils pkgs.e2fsprogs ];
        text = ''
          state_dir=${lib.escapeShellArg stateDir}
          config_path="$state_dir/openclaw.json"
          stamp="$state_dir/.migrated-package"
          current_pkg=${lib.escapeShellArg (toString openclawPackage)}

          if [ ! -r "$config_path" ]; then
            exit 0
          fi

          if [ -r "$stamp" ] && [ "$(cat "$stamp")" = "$current_pkg" ]; then
            exit 0
          fi

          tmpdir="$(mktemp -d)"
          trap 'rm -rf -- "$tmpdir"' EXIT
          cp "$config_path" "$tmpdir/openclaw.json"
          chmod 600 "$tmpdir/openclaw.json"

          cd "$state_dir"
          OPENCLAW_STATE_DIR="$state_dir" \
          OPENCLAW_CONFIG_PATH="$tmpdir/openclaw.json" \
          OPENCLAW_NIX_MODE=0 \
          OPENCLAW_DISABLE_PERSISTED_PLUGIN_REGISTRY=1 \
            openclaw doctor --fix --non-interactive --yes

          printf '%s\n' "$current_pkg" > "$stamp.tmp"
          mv -f "$stamp.tmp" "$stamp"
        '';
      };
    in
    {
      imports = [ inputs.nix-openclaw.homeManagerModules.openclaw ];
      home.packages = with pkgs; [ e2fsprogs gh git jq gh-token uv python3 file ];
      systemd.user.startServices = "sd-switch";
      systemd.user.services.openclaw-gateway = {
        Unit = {
          StartLimitIntervalSec = lib.mkForce 300;
          StartLimitBurst = lib.mkForce 5;
        };
        Service = {
          ExecStartPre = "${migrateScript}/bin/openclaw-migrate";
          TimeoutStartSec = lib.mkForce "5min";
          StandardOutput = lib.mkForce "journal";
          StandardError = lib.mkForce "journal";
          Restart = lib.mkForce "on-failure";
          RestartSec = lib.mkForce "10s";
        };
        # Ensure the gateway starts with the user manager at container boot,
        # not only when a session is opened.
        Install.WantedBy = lib.mkForce [ "default.target" ];
      };

      programs.openclaw = {
        enable = true;
        package = openclawPackage;
        toolNames = [ ];
        inherit stateDir;
        workspaceDir = workspace "orchestrator";
        skills = skillDefinitions;
        runtimePlugins = [ "tavily" ];
        environment.MOLTBOOK_API_KEY =
          "/run/openclaw-secrets/moltbook";
        environment.TAVILY_API_KEY =
          "/run/openclaw-secrets/tavily";

        config = {
          mcp.servers.nixos = {
            command = "uvx";
            args = [ "mcp-nixos" ];
          };
          channels.telegram = {
            enabled = true;
            tokenFile = "/run/openclaw-secrets/telegram";
            dmPolicy = "pairing";
          };
          bindings = [
            {
              agentId = "orchestrator";
              match = { channel = "telegram"; accountId = "*"; };
            }
          ];
          secrets.providers = {
            gateway-password = {
              source = "file";
              mode = "singleValue";
              path = "/run/openclaw-secrets/password";
            };
            litellm-key = {
              source = "file";
              mode = "singleValue";
              path = "/run/openclaw-secrets/litellm";
            };
            omniroute-key = {
              source = "file";
              mode = "singleValue";
              path = "/run/openclaw-secrets/omniroute";
            };
          };
          gateway = {
            mode = "local";
            bind = "loopback";
            port = 18789;
            auth = {
              mode = "password";
              password = secretRef "gateway-password";
            };
            trustedProxies = [ "127.0.0.1" ];
            controlUi.allowedOrigins = [
              "https://skyloft.tailb6874b.ts.net:8444"
            ];
          };
          talk.agentId = "orchestrator";

          skills.workshop.autonomous.mode = "off";

          browser = {
            enabled = true;
            defaultProfile = "openclaw";
            headless = true;
            executablePath = "${pkgs.chromium}/bin/chromium";

            ssrfPolicy.allowedHostnames = [
              "skyloft.tailb6874b.ts.net"
            ];
          };

          plugins = {
            entries = {
              browser.enabled = true;
              litellm.enabled = true;
              ollama.enabled = true;
              "memory-core".config.dreaming.enabled = false;
            };
          };

          agents = {
            ownership = "explicit";
            defaults = {
              systemAgent.agentId = "orchestrator";
              model.primary = "omniroute/${agents.orchestrator.model}";
              skipBootstrap = true;
              sandbox.mode = "off";
              subagents.requireAgentId = false;
              contextPruning = {
                mode = "cache-ttl";
                ttl = "1h"; # Adjust the TTL (default is 5 minutes)
              };
            };
            entries = lib.mapAttrs (name: agent: {
              inherit name;
              workspace = workspace name;
              agentDir = "${stateDir}/agents/${name}/agent";
              model = "omniroute/${agent.model}";
              skills = agent.skills;
              subagents.allowAgents = agent.allowAgents;
              tools.allow = agent.tools;
            }) agents;
          };
          models.providers = {
            omniroute = {
              baseUrl = "http://127.0.0.1:20128/v1";
              apiKey = secretRef "omniroute-key";
              api = "openai-completions";
              models = map mkModel omnirouteModelIds;
            };
            litellm = {
              baseUrl = "http://127.0.0.1:4000";
              apiKey = secretRef "litellm-key";
              api = "openai-completions";
              models = map mkModel litellmModelIds;
            };
            # Direct native Ollama on skyloft (auto-discovers other installed models too).
            ollama = {
              baseUrl = "http://127.0.0.1:11434";
              apiKey = "ollama-local";
              api = "ollama";
              timeoutSeconds = 300;
              models = [
                {
                  id = "openbmb/minicpm5-2b:latest";
                  name = "openbmb/minicpm5-2b:latest";
                  reasoning = false;
                  input = [ "text" ];
                  contextWindow = 32768;
                  maxTokens = 8192;
                  params.num_ctx = 32768;
                }
              ];
            };
            # Direct native Ollama on hyrulecastle over Tailscale.
            "ollama-hyrulecastle" = {
              baseUrl = "http://hyrulecastle.tailb6874b.ts.net:11434";
              apiKey = "ollama-local";
              api = "ollama";
              timeoutSeconds = 300;
              models = [
                {
                  id = "lfm3:latest";
                  name = "lfm3:latest";
                  reasoning = false;
                  input = [ "text" ];
                  contextWindow = 150528;
                  maxTokens = 14336;
                  params.num_ctx = 150528;
                }
                {
                  id = "AntLing/Ling-3.0-tiny:q8_0";
                  name = "AntLing/Ling-3.0-tiny:q8_0";
                  reasoning = false;
                  input = [ "text" ];
                  contextWindow = 131072;
                  maxTokens = 14336;
                  params = {
                    num_ctx = 131072;
                    temperature = 1.0;
                    top_p = 0.95;
                    top_k = 20;
                  };
                }
                {
                  id = "openbmb/minicpm5-2b:latest";
                  name = "openbmb/minicpm5-2b:latest";
                  reasoning = false;
                  input = [ "text" ];
                  contextWindow = 32768;
                  maxTokens = 8192;
                  params.num_ctx = 32768;
                }
              ];
            };
            # Direct llama-swap OpenAI-compatible endpoints (stable aliases).
            "llama-swap-skyloft" = {
              baseUrl = "http://127.0.0.1:9090/v1";
              apiKey = "not-needed";
              api = "openai-completions";
              models = [
                {
                  id = "qwen3-6-35b-a3b";
                  name = "skyloft · Qwen 3.6 35B-A3B";
                  reasoning = false;
                  input = [ "text" ];
                  contextWindow = 131072;
                  maxTokens = 8192;
                }
              ];
            };
            "llama-swap-hyrulecastle" = {
              baseUrl = "http://hyrulecastle.tailb6874b.ts.net:9090/v1";
              apiKey = "not-needed";
              api = "openai-completions";
              models = [
                {
                  id = "qwen3-6-35b-a3b";
                  name = "hyrulecastle · Qwen 3.6 35B-A3B";
                  reasoning = false;
                  input = [ "text" ];
                  contextWindow = 98304;
                  maxTokens = 8192;
                }
                {
                  id = "inkling-2-mini";
                  name = "hyrulecastle · Inkling 2 Mini";
                  reasoning = false;
                  input = [ "text" "image" ];
                  contextWindow = 131072;
                  maxTokens = 8192;
                }
              ];
            };
          };
          tools = {
            profile = "full";
            alsoAllow = [ "message" ];
            # Expose each agent's small allowlisted tool schemas directly instead of
            # hiding MCP tools behind dispatch_action (whose empty-properties `args`
            # object gets rewritten to a synthetic `reason` field and stripped to `{}`
            # by OmniRoute's Gemini schema sanitizer).
            toolSearch = false;

            web.search = {
              enabled = true;
              provider = "tavily";
            };

            exec = {
              host = "gateway";
              mode = "full";
            };

            fs.workspaceOnly = false;
          };
        };
      };

      # Regular files, not symlinks: OpenClaw rejects symlinked bootstrap files.
      # Runs after linkGeneration so HM's old-symlink cleanup can't delete the copies.
      home.activation.openclawWorkspaces = lib.hm.dag.entryAfter [ "linkGeneration" ] (
        lib.concatStrings (lib.concatLists (
          lib.mapAttrsToList (name: agent:
            lib.mapAttrsToList (filename: text:
              let
                src = builtins.toFile "${name}-${filename}" text;
                dest = "${workspace name}/${filename}";
              in ''
                run mkdir -p "${workspace name}"
                run rm -f "${dest}"
                run ${pkgs.coreutils}/bin/install -m 444 ${src} "${dest}"
              ''
            ) agent.files
          ) agents
        ))
      );
    };
}