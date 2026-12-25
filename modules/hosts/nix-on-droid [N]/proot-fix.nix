# Workaround for proot on Linux >= 6.6 kernels (Android 15/16, e.g. OnePlus 13):
# Official nix-on-droid release-24.05 bundles proot from 2024-05-04 which does not
# translate fchmodat2(2), causing coreutils cp/chmod to fail with ENOENT during
# Nix builds (see https://github.com/nix-community/nix-on-droid/pull/551).
#
# Note: nix-on-droid declares `build.activation` with `types.attrs` (shallow //),
# so per-key `lib.mkForce` on `build.activation.installProotStatic` is ignored.
# Instead we hook `build.activationAfter.prootFix`, which always runs right after
# `installProotStatic`, cleans up any stale `/bin/.proot-static.new`, and keeps
# our patched Termux proot (>= 5.1.107.105) wrapper in place whenever
# `/data/data/com.termux.nix/files/usr/proot-fixed/bin/proot` is installed.
{ ... }:
{
  flake.modules.nixOnDroid.proot-fix =
    { config, pkgs, ... }:
    let
      installationDir = config.build.installationDir;
      fixedDir = "${installationDir}/proot-fixed";
      prootWrapper = pkgs.writeScript "proot-static-wrapper" ''
        #!/system/bin/sh
        base=${fixedDir}
        if [ -x /system/bin/linker64 ]; then
          if PROOT_LOADER="$base/libexec/loader" "$base/bin/proot" --version >/dev/null 2>&1; then
            export PROOT_LOADER="$base/libexec/loader"
            exec "$base/bin/proot" "$@"
          fi
          if LD_LIBRARY_PATH="$base/lib" PROOT_LOADER="$base/libexec/loader" "$base/bin/proot" --version >/dev/null 2>&1; then
            export LD_LIBRARY_PATH="$base/lib"
            export PROOT_LOADER="$base/libexec/loader"
            exec "$base/bin/proot" "$@"
          fi
        else
          if LD_LIBRARY_PATH="$base/lib" PROOT_LOADER="$base/libexec/loader" /android/system/bin/linker64 "$base/bin/proot" --version >/dev/null 2>&1; then
            export LD_LIBRARY_PATH="$base/lib"
            export PROOT_LOADER="$base/libexec/loader"
            exec /android/system/bin/linker64 "$base/bin/proot" "$@"
          fi
        fi
        echo "fixed proot preflight failed; falling back to old proot" >&2
        unset LD_LIBRARY_PATH PROOT_LOADER PROOT_LOADER_32
        exec "$base/proot-old" "$@"
      '';
    in
    {
      build.activationAfter.prootFix = ''
        if test -x /android${fixedDir}/bin/proot; then
          $DRY_RUN_CMD rm $VERBOSE_ARG -f /bin/.proot-static.new
          if ! diff /bin/proot-static ${prootWrapper} > /dev/null 2>&1; then
            $DRY_RUN_CMD mkdir $VERBOSE_ARG --parents /bin
            $DRY_RUN_CMD cp $VERBOSE_ARG ${prootWrapper} /bin/.proot-static.tmp
            $DRY_RUN_CMD chmod $VERBOSE_ARG 755 /bin/.proot-static.tmp
            $DRY_RUN_CMD mv $VERBOSE_ARG /bin/.proot-static.tmp /bin/.proot-static.new
          fi
        fi
      '';
    };
}
