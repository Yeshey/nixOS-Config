
# modules/services/pi-coding-agent [Nn]/pi-coding-agent.nix
{ inputs, ... }:
{
  flake.modules.homeManager.pi-coding-agent =
    { lib, config, osConfig ? { }, pkgs, ... }:
    let
      tailnet = "tailb6874b.ts.net";
      hostName =
        let
          parent = osConfig.networking.anonymize.parentHostName or null;
        in
        if parent != null then parent else (osConfig.networking.hostName or "");

      hostUrl = host: port:
        if hostName == host then
          "http://127.0.0.1:${toString port}"
        else
          "http://${host}.${tailnet}:${toString port}";

      omnirouteHost = "skyloft.${tailnet}";
      omniroutePort = 8446;
      omnirouteBaseUrl =
        "https://${omnirouteHost}:${toString omniroutePort}/v1";

      ollamaPort = 11434;
      llamaSwapPort = 9090;

      defaultProvider = "hc-llama-swap";
      defaultModel = "polystrata/qwen4-35b-a3b-unbound-iq2";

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

      home.file."${config.programs.pi-coding-agent.configDir}/mcp.json".source =
        (pkgs.formats.json { }).generate "pi-coding-agent-mcp.json" {
          mcpServers = {
            nixos = {
              command = lib.getExe' pkgs.coreutils "env";
              args = [
                "-u"
                "_PYTHON_SYSCONFIGDATA_NAME"
                "-u"
                "_PYTHON_SYSCONFIGDATA_PATH"
                "-u"
                "PYTHONPATH"
                "-u"
                "PYTHONHOME"
                (lib.getExe pkgs.mcp-nixos)
              ];
              exposure = "direct";
              description = "Search NixOS packages, options, Home Manager, nix-darwin, and Nixpkgs versions";
            };
          };
        };

      home.file."${config.programs.pi-coding-agent.configDir}/extensions/rpc-refresh-models.ts".text = ''
        import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

        export default function (pi: ExtensionAPI) {
          pi.on("session_start", async (_event, ctx) => {
            if (ctx.mode !== "rpc" || process.env.PI_OFFLINE !== undefined) return;
            await ctx.modelRegistry.refresh({
              allowNetwork: true,
              force: true,
              signal: AbortSignal.timeout(3000),
            });
          });
        }
      '';

      systemd.user.services.pi-refresh-models = {
        Unit = {
          Description = "Refresh Pi dynamic model catalogs after rebuild";
          After = [ "sops-nix.service" "network-online.target" ];
          Wants = [ "sops-nix.service" ];
        };
        Service = {
          Type = "oneshot";
          TimeoutStartSec = 30;
          ExecStart = pkgs.writeShellScript "pi-refresh-models" ''
            export PATH="${lib.makeBinPath [ pkgs.nodejs pkgs.coreutils ]}:/run/current-system/sw/bin:$PATH"
            # Give local llama-swap/ollama a moment to rebind if restarted by the same rebuild.
            sleep 2
            printf '{"type":"get_state"}\n' \
              | ${lib.getExe piWrapped} --mode rpc --no-session --no-mcp >/dev/null
          '';
        };
      };

      home.activation.piRefreshModels = lib.hm.dag.entryAfter [ "reloadSystemd" ] ''
        if [[ -z "''${DRY_RUN:-}" ]]; then
          runtimeDir="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
          if [[ -S "$runtimeDir/bus" ]]; then
            XDG_RUNTIME_DIR="$runtimeDir" \
            DBUS_SESSION_BUS_ADDRESS="unix:path=$runtimeDir/bus" \
              ${pkgs.systemd}/bin/systemctl --user start --no-block pi-refresh-models.service || true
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
          inherit defaultProvider defaultModel;
          # Default to "low" reasoning effort for routine agentic turns (avoids long
          # hesitation loops on Qwen4; raise to "high" manually for hard planning/debugging).
          defaultThinkingLevel = "low";
          theme = "dark";

          packages = [
            "npm:@jmcombs/pi-tavily-search"
            "npm:@kevinhao/pi-models-discovery"
            "npm:pi-smart-compact"
            "npm:pi-context-tools"
            "npm:pi-loop-police"
            # "npm:pi-goal-x"
          ];

          compaction = {
            enabled = true;
            reserveTokens = 16384;
            keepRecentTokens = 8000;
          };

          # Align pi-smart-compact's idle auto-trigger with Pi's compaction point
          # (~114K on 128K models, ~228K on 256K BasinKV Qwen4 Unbound),
          # and lazy-load its own tool schemas to keep the fixed baseline smaller.
          smartCompact = {
            minContextPercent = 87;
            toolLoading = "lazy";
          };

          retry = {
            enabled = true;
            maxRetries = 3;
          };
        };

        models =
          let
            # Match hyrulecastle PolyStrata --max-context 131072 (elastic VMM KV grows on demand).
            # Compacts at ~115K (131072 - 16384 reserveTokens; smartCompact idle at 87% ≈ 114K).
            polystrataInklingLimits = {
              contextWindow = 131072;
              maxTokens = 16384;
            };
            # Match hyrulecastle PolyStrata Qwen4 Unbound --max-context 262144 (--basinkv sphere/wht_int4).
            # Compacts at ~246K (262144 - 16384 reserveTokens; smartCompact idle at 87% ≈ 228K).
            polystrata256kLimits = {
              contextWindow = 262144;
              maxTokens = 16384;
            };
            # Match RustingStrata (--ctx 32768) and llama.cpp (-c 32768) Inkling 2 Mini servers.
            inkling32kLimits = {
              contextWindow = 32768;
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
            # Match CPU-only skyloft llama.cpp Qwen4 Unbound v2.0 (-c 163840).
            # Compacts at ~147K (163840 - 16384 reserveTokens; smartCompact idle at 87% ≈ 143K).
            # Qwen4's llama.cpp Jinja chat template only supports low / high / xhigh reasoning_effort.
            skyloftQwen4Limits = {
              contextWindow = 163840;
              maxTokens = 16384;
              thinkingLevelMap = {
                minimal = null;
                medium = null;
                max = null;
                xhigh = "xhigh";
              };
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
                  "llama-cpp/qwen4-35b-a3b-unbound-iq2" = skyloftQwen4Limits;
                  "qwen4-35b-a3b-unbound" = skyloftQwen4Limits;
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
                  "polystrata/inkling-2-mini-q2" = polystrataInklingLimits;
                  "polystrata/inkling-2-mini-iq3" = polystrataInklingLimits;
                  "polystrata/inkling-2-mini-unbound-iq3" = polystrataInklingLimits;
                  "polystrata/caveling-2-mini-abliterated-iq3" = polystrataInklingLimits;
                  "polystrata/qwen4-35b-a3b-iq2" = polystrataInklingLimits;
                  "polystrata/qwen4-35b-a3b-unbound-iq2" = polystrata256kLimits;
                  "rustingstrata/inkling-2-mini-iq3" = inkling32kLimits;
                  "rustingstrata/inkling-2-mini-iq2" = inkling32kLimits;
                  "rustingstrata/inkling-2-mini-q2" = inkling32kLimits;
                  "llama-cpp/inkling-2-mini-iq3" = inkling32kLimits;
                  "llama-cpp/inkling-2-mini-q2" = inkling32kLimits;
                  "inkling-2-mini" = polystrataInklingLimits;
                  "inkling-2-mini-hq" = polystrataInklingLimits;
                  "inkling-2-mini-unbound" = polystrataInklingLimits;
                  "caveling-2-mini-abliterated" = polystrataInklingLimits;
                  "qwen4-35b-a3b" = polystrataInklingLimits;
                  "qwen4-35b-a3b-unbound" = polystrata256kLimits;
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
