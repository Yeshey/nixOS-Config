# Monitor live prefill/decode: curl -N http://hyrulecastle.tailb6874b.ts.net:9090/logs/stream/polystrata/qwen4-35b-a3b-unbound-iq3
# Active model stats (JSON):   curl -s http://hyrulecastle.tailb6874b.ts.net:9090/upstream/polystrata/qwen4-35b-a3b-unbound-iq3/v1/status | jq
# Monitor Web UI (active):     http://hyrulecastle.tailb6874b.ts.net:9090/upstream/polystrata/qwen4-35b-a3b-unbound-iq3/
# Unload / abort stuck job:    curl -s http://hyrulecastle.tailb6874b.ts.net:9090/unload
{ inputs, ... }:
{
  flake.modules.nixos.polystrata-qwen-4-unbound-iq3 =
    {
      config,
      pkgs,
      lib,
      ...
    }:
    let
      ls = inputs.self.lib.llamaSwap;
      polyCacheDir = inputs.self.lib.polystrata.cacheDir;
      modelId = "polystrata/qwen4-35b-a3b-unbound-iq3";
      aliases = [ "qwen4-35b-a3b-unbound" ];
      slug = "qwen4-35b-a3b-unbound-v2.0-iq3_xxs";
      stateDir = "${polyCacheDir}/${slug}";
      # nokeepai Qwen4-35B-A3B-Unbound v2.0 IQ3_XXS (2-shard imatrix GGUF):
      #   Shard 1 (15.27 GiB, 16,399,737,088 B): dense (Q8_0 embd/head/blk.39.attn_output) + routed experts (IQ3_XXS) + 1207 MTP
      #   Shard 2 (10.73 GiB, 11,520,258,240 B): IQ4_NL PLE n-gram table (byte-identical SHA-256 419b93856e79a6f2...; read via --ple-direct)
      modelPath = "${ls.modelDir}/Qwen4-35B-A3B-Unbound-IQ3_XXS-00001-of-00002.gguf";
      modelUrl = "https://huggingface.co/nokeepai/Qwen4-35B-A3B-Unbound-GGUF/resolve/main/IQ3_XXS/Qwen4-35B-A3B-Unbound-IQ3_XXS-00001-of-00002.gguf";
      plePath = "${ls.modelDir}/Qwen4-35B-A3B-Unbound-IQ3_XXS-00002-of-00002.gguf";
      pleUrl = "https://huggingface.co/nokeepai/Qwen4-35B-A3B-Unbound-GGUF/resolve/main/IQ3_XXS/Qwen4-35B-A3B-Unbound-IQ3_XXS-00002-of-00002.gguf";
      iq2PlePath = "${ls.modelDir}/Qwen4-35B-A3B-Unbound-IQ2_M-00002-of-00002.gguf";
      stockPlePath = "${ls.modelDir}/Qwen4-35B-A3B-UD-IQ2_XS-00002-of-00002.gguf";
      mmprojPath = "${ls.modelDir}/Qwen4-35B-A3B-mmproj-BF16.gguf";
      mmprojUrl = "https://huggingface.co/nokeepai/Qwen4-35B-A3B-Unbound-GGUF/resolve/main/mmproj-BF16.gguf";
      backupTensorPath = "${stateDir}/blk39.attn_output.orig.bin";
      polyCfg = config.services.llama-swap-engines.polystrata;
      polyPkg = polyCfg.package;

      # Idempotent Layer-39 Heads 9 & 12 GGUF patch (Qwen/Qwen4-35B-A3B HF Discussion #130,
      # validated in Niko1221/Strata#9003): zeroes Head 9 (Q8_0 blocks 72..79) and Head 12
      # (Q8_0 blocks 96..103) across all 2,048 rows of blk.39.attn_output.weight after saving
      # a one-time backup of the original 8,912,896-byte tensor.
      patchLayer39Heads = pkgs.writeScript "patch-qwen4-blk39-heads.py" ''
        #!${pkgs.python3}/bin/python3
        import os
        import struct
        import sys

        TARGET_TENSOR = "blk.39.attn_output.weight"
        GGML_TYPE_Q8_0 = 8
        EXPECTED_DIMS = (4096, 2048)
        BLOCK_BYTES = 34
        BLOCKS_PER_ROW = 128
        ROW_BYTES = BLOCKS_PER_ROW * BLOCK_BYTES  # 4352
        ROWS = 2048
        TOTAL_BYTES = ROWS * ROW_BYTES  # 8912896
        HEAD_RANGES = (
            (72 * BLOCK_BYTES, 80 * BLOCK_BYTES),   # Head 9: blocks 72..79
            (96 * BLOCK_BYTES, 104 * BLOCK_BYTES),  # Head 12: blocks 96..103
        )

        SCALAR_SIZES = {
            0: 1,   # UINT8
            1: 1,   # INT8
            2: 2,   # UINT16
            3: 2,   # INT16
            4: 4,   # UINT32
            5: 4,   # INT32
            6: 4,   # FLOAT32
            7: 1,   # BOOL
            10: 8,  # UINT64
            11: 8,  # INT64
            12: 8,  # FLOAT64
        }

        def read_exact(f, n):
            data = f.read(n)
            if len(data) != n:
                raise RuntimeError(f"Unexpected EOF reading {n} bytes (got {len(data)})")
            return data

        def read_u32(f):
            return struct.unpack("<I", read_exact(f, 4))[0]

        def read_u64(f):
            return struct.unpack("<Q", read_exact(f, 8))[0]

        def read_str(f):
            n = read_u64(f)
            return read_exact(f, n).decode("utf-8")

        def skip_value(f, vtype):
            if vtype in SCALAR_SIZES:
                f.seek(SCALAR_SIZES[vtype], os.SEEK_CUR)
            elif vtype == 8:  # STRING
                n = read_u64(f)
                f.seek(n, os.SEEK_CUR)
            elif vtype == 9:  # ARRAY
                elem_type = read_u32(f)
                count = read_u64(f)
                if elem_type in SCALAR_SIZES:
                    f.seek(SCALAR_SIZES[elem_type] * count, os.SEEK_CUR)
                else:
                    for _ in range(count):
                        skip_value(f, elem_type)
            else:
                raise RuntimeError(f"Unknown GGUF metadata value type: {vtype}")

        def read_uint_value(f, vtype):
            fmt = {0: "<B", 2: "<H", 4: "<I", 10: "<Q"}.get(vtype)
            if fmt is None:
                raise RuntimeError(f"Unexpected type {vtype} for general.alignment")
            return struct.unpack(fmt, read_exact(f, struct.calcsize(fmt)))[0]

        def main():
            if len(sys.argv) != 3:
                raise SystemExit(f"Usage: {sys.argv[0]} <model.gguf> <backup.bin>")
            gguf_path, backup_path = sys.argv[1], sys.argv[2]

            file_size = os.path.getsize(gguf_path)
            with open(gguf_path, "r+b") as f:
                magic = read_exact(f, 4)
                if magic != b"GGUF":
                    raise RuntimeError(f"Invalid GGUF magic: {magic!r}")
                version = read_u32(f)
                if version != 3:
                    raise RuntimeError(f"Expected GGUF v3, got v{version}")
                tensor_count = read_u64(f)
                kv_count = read_u64(f)

                alignment = 32
                for _ in range(kv_count):
                    key = read_str(f)
                    vtype = read_u32(f)
                    if key == "general.alignment":
                        alignment = read_uint_value(f, vtype)
                        if alignment == 0 or (alignment & (alignment - 1)) != 0:
                            raise RuntimeError(f"Invalid general.alignment: {alignment}")
                    else:
                        skip_value(f, vtype)

                found = None
                for _ in range(tensor_count):
                    name = read_str(f)
                    n_dims = read_u32(f)
                    dims = tuple(read_u64(f) for _ in range(n_dims))
                    ggml_type = read_u32(f)
                    rel_offset = read_u64(f)
                    if name == TARGET_TENSOR:
                        found = (dims, ggml_type, rel_offset)

                if found is None:
                    raise RuntimeError(f"Tensor {TARGET_TENSOR!r} not found in {gguf_path}")

                dims, ggml_type, rel_offset = found
                if ggml_type != GGML_TYPE_Q8_0:
                    raise RuntimeError(
                        f"{TARGET_TENSOR} ggml_type mismatch: expected {GGML_TYPE_Q8_0} (Q8_0), got {ggml_type}"
                    )
                if dims != EXPECTED_DIMS:
                    raise RuntimeError(
                        f"{TARGET_TENSOR} dims mismatch: expected {EXPECTED_DIMS}, got {dims}"
                    )

                pos = f.tell()
                data_start = ((pos + alignment - 1) // alignment) * alignment
                tensor_offset = data_start + rel_offset
                if tensor_offset + TOTAL_BYTES > file_size:
                    raise RuntimeError(
                        f"{TARGET_TENSOR} range [{tensor_offset}, {tensor_offset + TOTAL_BYTES}) exceeds file size {file_size}"
                    )

                f.seek(tensor_offset)
                raw = read_exact(f, TOTAL_BYTES)

                zero_slice = b"\x00" * (8 * BLOCK_BYTES)
                already_patched = True
                for r in range(ROWS):
                    base = r * ROW_BYTES
                    for lo, hi in HEAD_RANGES:
                        if raw[base + lo : base + hi] != zero_slice:
                            already_patched = False
                            break
                    if not already_patched:
                        break

                if already_patched:
                    print(f"[patch-qwen4-blk39-heads] {TARGET_TENSOR} heads 9 & 12 already zeroed.", file=sys.stderr)
                    return

                if not os.path.exists(backup_path):
                    os.makedirs(os.path.dirname(backup_path), exist_ok=True)
                    tmp_backup = f"{backup_path}.tmp.{os.getpid()}"
                    with open(tmp_backup, "wb") as bf:
                        bf.write(raw)
                        bf.flush()
                        os.fsync(bf.fileno())
                    os.replace(tmp_backup, backup_path)
                    print(f"[patch-qwen4-blk39-heads] Saved {TOTAL_BYTES}-byte backup to {backup_path}.", file=sys.stderr)

                patched = bytearray(raw)
                for r in range(ROWS):
                    base = r * ROW_BYTES
                    for lo, hi in HEAD_RANGES:
                        patched[base + lo : base + hi] = zero_slice

                f.seek(tensor_offset)
                f.write(patched)
                f.flush()
                os.fsync(f.fileno())
                print(
                    f"[patch-qwen4-blk39-heads] Zeroed heads 9 & 12 in {TARGET_TENSOR} at offset {tensor_offset}.",
                    file=sys.stderr,
                )

        if __name__ == "__main__":
            main()
      '';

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
            "131072"
            # Read shard 2's 10.73 GiB PLE n-gram table via O_DIRECT + ~100 MB row cache (upstream #464),
            # avoiding Linux/btrfs mmap readahead thrashing and keeping page cache free for cold experts.
            "--ple-direct"
            # Note: PolyStrata enforces SM80+ at runtime for --kv nvfp4 (engine.cpp:6172 rejects Turing sm_75).
            # Fall back to paged BasinKV with quest/int8 and a 4,096-tok resident hot slab for full 128K
            # coverage inside a 1,452 MiB CoW host pool (11 full-attn layers x 8,192 blocks x 16,896 B).
            "--basinkv"
            "--basinkv-pool-mib"
            "1452"
            "--basinkv-index"
            "quest"
            "--basinkv-kv-quant"
            "int8"
            "--basinkv-resident"
            "4096"
            "--vram-pool"
            "--vram-reserve-mib"
            "384"
            # 5.5 GiB O_DIRECT uncached cold-expert pool avoids double-buffering shard 1 in page cache.
            "--ram-experts-mib"
            "5632"
            "--pool-uncached"
            "--expert-swaps"
            "32"
            "--tail-skip"
            "0"
            "--leviathan"
            "--prompt-cache"
            "4"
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
          # Per PolyStrata docs/OLDER_GPUS.md for Turing (sm_75): run BF16 projections on FP16 tensor cores.
          env = {
            STRATA_BF16_TC = "1";
          };
          # Verified anti-loop sampling paired with stochastic top-16 Leviathan MTP (T=1.0).
          sampling = {
            temperature = 1.0;
            top_p = 0.95;
            top_k = 20;
            min_p = 0.0;
            presence_penalty = 0.5;
            repetition_penalty = 1.0;
            penalty_last_n = 256;
          };
          # Keep thinking across turns (paired with Pi defaultThinkingLevel = "high" per vllm#72149
          # to prevent empty <think></think> thinking collapse).
          preserve_thinking = true;
          reasoning_loop_recovery = "wrap";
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

      startScript = pkgs.writeShellScript "llama-swap-start-polystrata-qwen-4-unbound-iq3" ''
        set -euo pipefail
        port="$1"

        ${ls.mkEnsureFile {
          inherit pkgs lib;
          path = modelPath;
          url = modelUrl;
          label = "Qwen4-35B-A3B-Unbound v2.0 shard 1/2 (nokeepai IQ3_XXS weights + 1207 MTP, 15.27 GiB)";
        }}

        ${pkgs.coreutils}/bin/mkdir -p ${lib.escapeShellArg stateDir}
        (
          ${pkgs.util-linux}/bin/flock -x 9
          ${patchLayer39Heads} ${lib.escapeShellArg modelPath} ${lib.escapeShellArg backupTensorPath}
        ) 9>${lib.escapeShellArg "${stateDir}/.patch-blk39.lock"}

        # Reuse cached Qwen4 IQ4_NL PLE shard (byte-identical SHA-256 419b93856e79a6f2..., 11520258240 B)
        # via hardlink or symlink when present to avoid re-downloading and duplicating 10.73 GiB on disk.
        if [ ! -f ${lib.escapeShellArg plePath} ]; then
          for candidate in ${lib.escapeShellArg iq2PlePath} ${lib.escapeShellArg stockPlePath}; do
            if [ -f "$candidate" ] && [ "$(${pkgs.coreutils}/bin/stat -c %s "$candidate")" = "11520258240" ]; then
              ${pkgs.coreutils}/bin/ln "$candidate" ${lib.escapeShellArg plePath} 2>/dev/null \
                || ${pkgs.coreutils}/bin/ln -s "$candidate" ${lib.escapeShellArg plePath} \
                || true
              break
            fi
          done
        fi

        ${ls.mkEnsureFile {
          inherit pkgs lib;
          path = plePath;
          url = pleUrl;
          label = "Qwen4-35B-A3B-Unbound v2.0 shard 2/2 (IQ4_NL PLE n-gram table, 10.73 GiB)";
        }}

        ${ls.mkEnsureFile {
          inherit pkgs lib;
          path = mmprojPath;
          url = mmprojUrl;
          label = "Qwen4-35B-A3B vision projector (mmproj-BF16, 903 MB)";
        }}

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
        name = "PolyStrata · Qwen4 35B-A3B Unbound v2.0 (IQ3_XXS)";
        description = "35B-A3B MoE · Unbound v2.0 uncensored + Layer-39 H9/H12 anti-loop patch + 1207 MTP (--leviathan) · 15.27 GiB + 10.73 GiB PLE · 128K BasinKV (quest/int8, 4K hot) · CPU elastic vision";
        inherit aliases;
        useModelName = modelId;
        proxy = "http://127.0.0.1:\${PORT}";
        checkEndpoint = "/health";
        cmd = "${startScript} \${PORT}";
        metadata = {
          engine = "polystrata";
          quant = "IQ3_XXS";
          variant = "unbound-v2.0";
          mtp = true;
          basinkv = true;
          context = 131072;
          vision = true;
        };
      }
      // lib.optionalAttrs (polyCfg.ttl != null) {
        ttl = polyCfg.ttl;
      };
    };
}
