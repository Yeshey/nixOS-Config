# AGENTS.md

NixOS / nix-darwin / Home Manager flake using the **dendritic pattern** (`flake-parts` + `import-tree` + `flake-file`).

## Core Rules

- **Never edit `flake.nix` directly.** Declare inputs in a module's `flake-parts.nix` under `flake-file.inputs.*` and regenerate with `nix run .#write-flake`.
- **Every `.nix` file under `modules/` is auto-imported** by `import-tree` as a `flake-parts` module. Do not place plain `callPackage` expressions under `modules/`; put custom packages under `packages/<name>/package.nix` (exposed via `pkgs.local.<name>`).
- **Stage new files before running Nix commands** (`git add -N <path>`), or flake evaluation ignores untracked files.
- **Unfree packages** (`cudaPackages.*`, etc.) are allowed inside NixOS/HM modules (`system-minimal` sets `nixpkgs.config.allowUnfree = true`), not bare `perSystem` `pkgs`.

## Directory & Naming Conventions

- Platform tags in folder names: `[N]` NixOS, `[D]` nix-darwin, `[n]` HM Linux, `[d]` HM Darwin, `[G]` generic/flake-level.
- Modules are exported under `flake.modules.{nixos,darwin,homeManager,nixOnDroid}.<name>` and imported via `inputs.self.modules.<platform>.<name>`.
- Base modules imported by multiple sibling modules (e.g. `llama-swap`) must wrap their definitions with a unique `key = "...";` so NixOS deduplicates repeated imports of the deferred module.
- Overlays available in NixOS/HM: `pkgs.unstable.<pkg>`, `pkgs.unstable-small.<pkg>` (NixOS), `pkgs.nur.<pkg>`, `pkgs.local.<pkg>`.
  - `modules/system/system types/1 - system-minimal [NDnd]/nixos/nixos-minimal-tier.nix` adds `inputs.nixpkgs-unstable` (`pkgs.unstable`) and `inputs.nixpkgs-unstable-small` (`pkgs.unstable-small`) to the `pkgs` closure via `nixpkgs.overlays`, inheriting `final.config` (e.g. `allowUnfree`). `darwin-minimal.nix` and `standalone-hm.nix` provide `pkgs.unstable` the same way, and NixOS/Darwin HM inherits it via `useGlobalPkgs = true`.
  - Throughout NixOS and HM modules, pull unstable packages directly from `pkgs`—either as `pkgs.unstable.<pkg>` (e.g. `package = pkgs.unstable.<pkg>;`, `pkgs.unstable.<pkg>.override { ... }`) or `unstable.<pkg>` inside `with pkgs; [ ... ]` lists—without passing or importing `nixpkgs-unstable` manually. Use `pkgs.unstable-small.<pkg>` on NixOS when tracking `nixos-unstable-small`.
- Impermanence: guard persistent paths with `inputs.self.lib.mkIfPersistence config { ... }` in a sibling `impermanence.nix`.
- Secrets: managed with `sops-nix` (`secrets/secrets.yaml`).

## Hosts

- `hyrulecastle` (`x86_64-linux`): Lenovo Legion laptop — i7-9750H (6c/12t), 16 GB RAM, RTX 2060 Mobile (6 GB VRAM, Turing `sm_75`), PRIME offload, `zswap` (`maxPoolPercent = 50`).
- `skyloft` (`aarch64-linux`): Oracle cloud server.
- `onikao` (`x86_64-linux`): AMD GPU host.
- `kakariko` (`x86_64-linux`): Surface Pro 7.

## Local LLM Hosting (`llama-swap`)

- Base service & shared helpers (`flake.lib.llamaSwap`): `modules/services/hosting/llama-swap/llama-swap.nix` (port `9090`, user `llama-swap`, `/var/cache/llama-swap`, `/var/lib/llama-swap`, btrfs `+m` no-compress on `models/`).
- Engines & models live under `modules/services/hosting/llama-swap/engines/<engine> [N]/` (`llama-cpp`, `polystrata`, `rustingstrata`, `strata`) with per-model modules in `models/*.nix` exporting `<engine>/<model>` IDs in `llama-swap`.
- Each engine module is keyed and exposes its package via `services.llama-swap-engines.<engine>.package` so adding a new LLM only needs a small model module importing its engine.
- `llama-swap` tokenizes `cmd` directly (no shell); wrap multi-step launch logic in `pkgs.writeShellScript` ending with `exec` so `SIGTERM` reaches the engine cleanly.
- Keep `MemoryDenyWriteExecute = lib.mkForce false` on `llama-swap.service` for CUDA/NVRTC JIT and Vulkan shader compilation.

## Deployment (`deploy-rs`)

- Remote deployment config: `modules/hosts/deploy-rs [N]/deploy.nix` (exposes app `.#deploy-rs`).
- Configured nodes (both use `sshUser = "root"` and `remoteBuild = true`, so derivations build on the target host):
  - `skyloft` (`143.47.53.175`, `aarch64-linux`)
  - `onikao` (`100.74.87.65` over Tailscale, `x86_64-linux`)
- Deploy from the flake root (replace `.#skyloft` with `.#onikao` as needed):
  ```bash
  nix run .#deploy-rs -- .#skyloft \
    --auto-rollback true --magic-rollback true \
    --confirm-timeout 180 --skip-checks
  ```
  - `--skip-checks` skips evaluating cross-architecture `deployChecks` on the deploying machine.
  - `--confirm-timeout 180` gives slower remote activations enough time to reconnect before magic rollback reverts the profile.
- Manual rollback on the target host (if SSH stays up but magic-rollback / internet does not):
  ```bash
  nix-env --list-generations --profile /nix/var/nix/profiles/system
  /nix/var/nix/profiles/system-<N>-link/bin/switch-to-configuration switch
  ```
- For local hosts (`hyrulecastle`, `kakariko`, etc.), switch directly with `sudo nixos-rebuild switch --flake .#<host>` (or the `update` shell alias).
