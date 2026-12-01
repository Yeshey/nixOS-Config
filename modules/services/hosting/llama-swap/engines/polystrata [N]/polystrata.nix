{ inputs, ... }:
let
  cacheDir = "/var/cache/llama-swap/polystrata";

  polystrataEngine = {
    key = "flake.modules.nixos.llama-swap-polystrata:base";
    imports = [
      (
        {
          config,
          pkgs,
          lib,
          ...
        }:
        let
          cudaPackages = pkgs.unstable.cudaPackages;

          runtimeLibs = [
            (lib.getLib cudaPackages.libcublas)
            (lib.getLib cudaPackages.cuda_cudart)
            (lib.getLib pkgs.stdenv.cc.cc.lib)
          ];

          pythonEnv = pkgs.python3.withPackages (
            ps: with ps; [
              numpy
              jinja2
              regex
              pyyaml
              tqdm
              requests
              pillow
              psutil
            ]
          );

          defaultPkg = pkgs.stdenvNoCC.mkDerivation {
            pname = "polystrata";
            version = "0.2.20-poly.8";

            src = pkgs.fetchurl {
              url = "https://github.com/simplexai-labs/PolyStrata/releases/download/v0.2.20-poly.8/strata-poly-linux-x64-cuda13-5f7cf81219316258.tar.gz";
              hash = "sha256-p/u0UF1qsuYdEGwXjehylvAxnA6Lflg/2wN8s9vIWBQ=";
            };

            sourceRoot = ".";

            nativeBuildInputs = [
              pkgs.autoPatchelfHook
              pkgs.makeWrapper
            ];

            buildInputs = runtimeLibs;

            # libcuda.so.1 is provided at runtime by the host NVIDIA driver in /run/opengl-driver/lib.
            autoPatchelfIgnoreMissingDeps = [ "libcuda.so.1" ];

            dontBuild = true;
            dontStrip = true;

            installPhase = ''
              runHook preInstall

              mkdir -p "$out/bin" "$out/share/polystrata"
              install -m 0755 strata-poly "$out/bin/strata-poly"
              install -m 0755 strata-vision "$out/bin/strata-vision"
              install -m 0644 BUILD.json "$out/share/polystrata/BUILD.json"
              cp -r ${inputs.polystrata}/terminal "$out/share/polystrata/terminal"

              cat > "$out/bin/polystrata-serve" <<EOF
              #!${pkgs.runtimeShell}
              export PYTHONPATH="$out/share/polystrata/terminal\''${PYTHONPATH:+:\$PYTHONPATH}"
              exec ${pythonEnv}/bin/python3 -B "$out/share/polystrata/terminal/serve/server.py" "\$@"
              EOF
              chmod 0755 "$out/bin/polystrata-serve"

              cat > "$out/bin/polystrata-extract-tokenizer" <<EOF
              #!${pkgs.runtimeShell}
              export PYTHONPATH="$out/share/polystrata/terminal/tools:$out/share/polystrata/terminal\''${PYTHONPATH:+:\$PYTHONPATH}"
              exec ${pythonEnv}/bin/python3 -B -c 'import sys, strata_tokenizer as ST; ST.extract(sys.argv[1], sys.argv[2])' "\$@"
              EOF
              chmod 0755 "$out/bin/polystrata-extract-tokenizer"

              runHook postInstall
            '';

            postFixup = ''
              # Keep executable basename as "strata-poly" so server.py's poly_engine(cfg) detects it.
              wrapProgram "$out/bin/strata-poly" \
                --prefix LD_LIBRARY_PATH : "${lib.makeLibraryPath runtimeLibs}:/run/opengl-driver/lib"
              wrapProgram "$out/bin/strata-vision" \
                --prefix LD_LIBRARY_PATH : "${lib.makeLibraryPath runtimeLibs}:/run/opengl-driver/lib"
            '';

            meta = {
              description = "PolyStrata CUDA inference engine (strata-poly, strata-vision, HTTP server)";
              homepage = "https://github.com/simplexai-labs/PolyStrata";
              platforms = [ "x86_64-linux" ];
              mainProgram = "strata-poly";
            };
          };
        in
        {
          imports = [ inputs.self.modules.nixos.llama-swap ];

          options.services.llama-swap-engines.polystrata = {
            package = lib.mkOption {
              type = lib.types.package;
              default = defaultPkg;
              description = "PolyStrata package used by llama-swap polystrata model modules.";
            };
            allowedHosts = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default =
                let
                  host = config.networking.hostName;
                in
                [
                  host
                  "${host}.local"
                  "${host}.tailb6874b.ts.net"
                ];
              description = "Extra Host header names accepted by PolyStrata server.py via config allowed_hosts.";
            };
            threads = lib.mkOption {
              type = lib.types.nullOr lib.types.int;
              default = null;
              description = "Optional CPU thread cap for CPU experts and elastic vision (--threads). Null lets PolyStrata auto-select.";
            };
            ttl = lib.mkOption {
              type = lib.types.nullOr lib.types.int;
              default = null;
              description = "Optional idle unload TTL override in seconds for PolyStrata models in llama-swap (null inherits globalTTL).";
            };
          };

          config = {
            environment.systemPackages = [ config.services.llama-swap-engines.polystrata.package ];

            systemd.tmpfiles.rules = [
              "d ${cacheDir} 0750 llama-swap llama-swap -"
            ];
          };
        }
      )
    ];
  };
in
{
  flake.lib.polystrata = {
    inherit cacheDir;
  };

  flake.modules.nixos.llama-swap-polystrata = polystrataEngine;
  flake.modules.nixos.polystrata = polystrataEngine;
}
