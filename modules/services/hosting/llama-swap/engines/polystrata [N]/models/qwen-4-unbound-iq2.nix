# Monitor live prefill/decode: curl -N http://hyrulecastle.tailb6874b.ts.net:9090/logs/stream/polystrata/qwen4-35b-a3b-unbound-iq2
# Active model stats (JSON):   curl -s http://hyrulecastle.tailb6874b.ts.net:9090/upstream/polystrata/qwen4-35b-a3b-unbound-iq2/v1/status | jq
# Monitor Web UI (active):     http://hyrulecastle.tailb6874b.ts.net:9090/upstream/polystrata/qwen4-35b-a3b-unbound-iq2/
# Unload / abort stuck job:    curl -s http://hyrulecastle.tailb6874b.ts.net:9090/unload
{ inputs, ... }:
{
  flake.modules.nixos.polystrata-qwen-4-unbound-iq2 =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    let
      ls = inputs.self.lib.llamaSwap;
      polyCacheDir = inputs.self.lib.polystrata.cacheDir;
      modelId = "polystrata/qwen4-35b-a3b-unbound-iq2";
      aliases = [ "qwen4-35b-a3b-unbound" ];
      slug = "qwen4-35b-a3b-unbound-v2.0-iq2_m";
      stateDir = "${polyCacheDir}/${slug}";
      # nokeepai Qwen4-35B-A3B-Unbound v2.0 IQ2_M (2-shard imatrix GGUF, calibrated on 2,528 tensors):
      #   Post-trained uncensored rebuild preserving Vision, PLE, and 1207 MTP.
      #   Shard 1 (14.00 GB): dense (Q8_0 embd/head) + routed experts (IQ2_S/IQ3_S/IQ4_XS) + 1207 MTP
      #   Shard 2 (11.52 GB): IQ4_NL PLE n-gram table (byte-identical to stock Unsloth shard 2; read via --ple-direct)
      modelPath = "${ls.modelDir}/Qwen4-35B-A3B-Unbound-IQ2_M-00001-of-00002.gguf";
      modelUrl = "https://huggingface.co/nokeepai/Qwen4-35B-A3B-Unbound-GGUF/resolve/main/IQ2_M/Qwen4-35B-A3B-Unbound-IQ2_M-00001-of-00002.gguf";
      plePath = "${ls.modelDir}/Qwen4-35B-A3B-Unbound-IQ2_M-00002-of-00002.gguf";
      pleUrl = "https://huggingface.co/nokeepai/Qwen4-35B-A3B-Unbound-GGUF/resolve/main/IQ2_M/Qwen4-35B-A3B-Unbound-IQ2_M-00002-of-00002.gguf";
      stockPlePath = "${ls.modelDir}/Qwen4-35B-A3B-UD-IQ2_XS-00002-of-00002.gguf";
      mmprojPath = "${ls.modelDir}/Qwen4-35B-A3B-mmproj-BF16.gguf";
      mmprojUrl = "https://huggingface.co/nokeepai/Qwen4-35B-A3B-Unbound-GGUF/resolve/main/mmproj-BF16.gguf";
      polyCfg = config.services.llama-swap-engines.polystrata;
      polyPkg = polyCfg.package;

      serverConfig = pkgs.writeText "polystrata-${slug}-config.json" (
        builtins.toJSON {
          exe = "${polyPkg}/bin/strata-poly";
          arch = "qwen4exp";
          model_name = modelId;
          inherit aliases;
          tokenizer = "${stateDir}/tokenizer";
          allowed_hosts = polyCfg.allowedHosts;
          args = [
            "--model"
            modelPath
            "--serve"
            "--max-context"
            "262144"
            # Read shard 2's 11.52 GB PLE n-gram table via O_DIRECT + ~100 MB row cache (upstream #464),
            # avoiding Linux/btrfs mmap readahead thrashing and keeping page cache free for cold experts.
            "--ple-direct"
            # BasinKV sparse KV offload + lookahead prefetch with a full-256K paged CoW cold pool:
            # keeps a fixed 2,048-tok FP16 hot slab + SphereIndex INT4 (~93 MiB VRAM) and an explicit
            # 1,452 MiB WHT-INT4 CoW cold pool (11 full-attn layers [10 trunk + 1 MTP] x 16,384 blocks
            # x 8,448 B = 180,224 blocks = exact 262,144-token capacity). Do NOT use --basinkv-paged
            # (--basinkv-pool-mib auto), which clamps the pool to 512 MiB (63,550 blocks, ~92K max)
            # and throws BasinKvPoolExhausted on long prompts. Must not be combined with --kv or --kv-resident.
            "--basinkv"
            "--basinkv-pool-mib"
            "1452"
            "--basinkv-index"
            "sphere"
            "--basinkv-kv-quant"
            "wht_int4"
            "--vram-pool"
            "--vram-reserve-mib"
            "384"
            # On 16 GB RAM, a 5.5 GiB O_DIRECT uncached cold-expert pool (--pool-uncached) avoids
            # double-buffering shard 1 (13.0 GiB) in the Linux page cache (which otherwise thrashes
            # SSD page faults with --ram-experts-mib 0 at ~2-4 tok/s) while staying below the swap
            # cliff (measured ~254 tok/s warm prefill, ~25 tok/s warm decode, ~3.5-4.5 GiB MemAvailable
            # all the way through 261K context).
            "--ram-experts-mib"
            "5632"
            "--pool-uncached"
            # Adapt the VRAM expert cache to active topics from RAM page cache.
            "--expert-swaps"
            "32"
            # Keep all 8 routed experts active (disable CPU tail-skipping so rank 7-8 misses
            # don't add logit noise that nudges IQ2_M into hesitation/tool loops).
            "--tail-skip"
            "0"
            # Lossless Leviathan speculative rejection sampling (stochastic MTP enabled by default
            # under --leviathan) so sampled requests (temperature > 0) keep full MTP speedup instead
            # of falling back to greedy T=0; explicit temperature=0 requests still use pure greedy MTP.
            "--leviathan"
            # Fork-safe + multi-conversation prefix/session caching (zero-copy CoW prefixes inside
            # the 1,452 MiB paged BasinKV pool, with LRU prefix eviction when a single session grows
            # toward 256K, plus disk-backed conversation parking):
            "--prompt-cache"
            "6"
            "--checkpoint-dtype"
            "bf16"
            "--radix-prefix"
            "--shared-prefix-mib"
            "512"
            "--shared-prefix-dir"
            "${stateDir}/shared-prefix"
            "--conversation-cache-mib"
            "1024"
            "--conversation-cache-min-free-mib"
            "2560"
            "--park-checkpoints"
            "2"
            "--conversation-cache-dir"
            "${stateDir}/conv-cache"
            "--conversation-cache-disk-mib"
            "4096"
            "--expert-profile"
            "${stateDir}/experts.prof"
          ]
          ++ lib.optionals (polyCfg.threads != null) [
            "--threads"
            (toString polyCfg.threads)
          ];
          # Disable PolyStrata rule #3354's silent greedy (T=0) override on MTP models when a
          # client omits sampling parameters. With --leviathan, omitted-sampling requests run
          # lossless stochastic MTP with mild anti-repetition penalties (verified supported inside
          # verify_leviathan without disabling MTP drafting): temperature 0.85 + min_p 0.05 +
          # presence_penalty 0.4 over the last 256 tokens breaks thinking hesitation loops without
          # corrupting code/JSON syntax, while explicit client temperature=0 stays pure greedy MTP.
          sampling = {
            temperature = 0.85;
            top_p = 0.95;
            top_k = 20;
            min_p = 0.05;
            presence_penalty = 0.4;
            penalty_last_n = 256;
          };
          # Strip thinking blocks from turns prior to the latest user message (keeps full
          # reasoning + KV prefix reuse across tool calls within the active user turn, while
          # stopping old "Let me..." chains from self-conditioning later turns).
          preserve_thinking = false;
          # Use "wrap" (not "stop"): activates PolyStrata's reasoning_hesitation_score() every 128
          # tokens to catch short-line "Let me..." hesitation loops and cleanly close </think> so
          # the model emits its tool call/answer instead of getting stream-aborted.
          reasoning_loop_recovery = "wrap";
          # If the model emits EOS while still inside <think>, close </think> once so it can
          # finish with a tool call or answer instead of returning an empty reply (#1053).
          reasoning_close_retry = true;
          vision = {
            exe = "${polyPkg}/bin/strata-vision";
            mmproj = mmprojPath;
            model = modelPath;
            gpu = false;
            elastic = true;
            max_tokens = 512;
          }
          // lib.optionalAttrs (polyCfg.threads != null) {
            threads = polyCfg.threads;
          };
        }
      );

      startScript = pkgs.writeShellScript "llama-swap-start-polystrata-qwen-4-unbound-iq2" ''
        set -euo pipefail
        port="$1"

        ${ls.mkEnsureFile {
          inherit pkgs lib;
          path = modelPath;
          url = modelUrl;
          label = "Qwen4-35B-A3B-Unbound v2.0 shard 1/2 (nokeepai IQ2_M weights + 1207 MTP, 14.00 GB)";
        }}

        # Reuse cached stock Qwen4 IQ4_NL PLE shard (byte-identical SHA-256 419b9385..., 11520258240 B)
        # via hardlink or symlink when present to avoid re-downloading and duplicating 11.52 GB on disk.
        if [ ! -f ${lib.escapeShellArg plePath} ] && [ -f ${lib.escapeShellArg stockPlePath} ]; then
          if [ "$(${pkgs.coreutils}/bin/stat -c %s ${lib.escapeShellArg stockPlePath})" = "11520258240" ]; then
            ${pkgs.coreutils}/bin/ln ${lib.escapeShellArg stockPlePath} ${lib.escapeShellArg plePath} 2>/dev/null \
              || ${pkgs.coreutils}/bin/ln -s ${lib.escapeShellArg stockPlePath} ${lib.escapeShellArg plePath} \
              || true
          fi
        fi

        ${ls.mkEnsureFile {
          inherit pkgs lib;
          path = plePath;
          url = pleUrl;
          label = "Qwen4-35B-A3B-Unbound v2.0 shard 2/2 (IQ4_NL PLE n-gram table, 11.52 GB)";
        }}

        ${ls.mkEnsureFile {
          inherit pkgs lib;
          path = mmprojPath;
          url = mmprojUrl;
          label = "Qwen4-35B-A3B vision projector (mmproj-BF16, 903 MB)";
        }}

        ${pkgs.coreutils}/bin/mkdir -p ${lib.escapeShellArg stateDir}
        ${pkgs.coreutils}/bin/install -d -m 0700 ${lib.escapeShellArg "${stateDir}/shared-prefix"} ${lib.escapeShellArg "${stateDir}/conv-cache"}
        if [ ! -f ${lib.escapeShellArg "${stateDir}/tokenizer/vocab.json"} ]; then
          (
            ${pkgs.util-linux}/bin/flock -x 9
            if [ ! -f ${lib.escapeShellArg "${stateDir}/tokenizer/vocab.json"} ]; then
              ${polyPkg}/bin/polystrata-extract-tokenizer \
                ${lib.escapeShellArg modelPath} \
                ${lib.escapeShellArg stateDir}
            fi
          ) 9>${lib.escapeShellArg "${stateDir}/.tokenizer.lock"}
        fi

        exec ${polyPkg}/bin/polystrata-serve \
          --engine strata \
          --config ${lib.escapeShellArg serverConfig} \
          --host 127.0.0.1 \
          --port "$port" \
          --no-api-key
      '';
    in
    {
      imports = [ inputs.self.modules.nixos.llama-swap-polystrata ];

      services.llama-swap.settings.models.${modelId} = {
        name = "PolyStrata · Qwen4 35B-A3B Unbound v2.0 (IQ2_M)";
        description = "35B-A3B MoE · Unbound v2.0 uncensored + 1207 MTP (--leviathan) · 14.00 GB + 11.52 GB PLE · 256K BasinKV (sphere/wht_int4) · CPU elastic vision";
        inherit aliases;
        useModelName = modelId;
        proxy = "http://127.0.0.1:\${PORT}";
        checkEndpoint = "/health";
        cmd = "${startScript} \${PORT}";
        metadata = {
          engine = "polystrata";
          quant = "IQ2_M";
          variant = "unbound-v2.0";
          mtp = true;
          basinkv = true;
          context = 262144;
          vision = true;
        };
      }
      // lib.optionalAttrs (polyCfg.ttl != null) {
        ttl = polyCfg.ttl;
      };
    };
}
