# Photonicat 2 kernel: a nixpkgs kernel + the Armbian rockchip64 patches the
# board needs for its kernel series + the board DTS, configured for just this
# board (linux-config.nix).
#
# Supported series are the subdirectories of patches/linux. Each series has
# its own patch set because Armbian carries a different set per series (e.g.
# PWMv4 v4 vs v5, the NPU/GPU power-domain work only on 7.x).
{
  lib,
  kernel,
}:

let
  series = lib.versions.majorMinor kernel.version;
  patchDir = ../patches/linux + "/${series}";
  supported = builtins.attrNames (
    lib.filterAttrs (_: t: t == "directory") (builtins.readDir ../patches/linux)
  );

  patchFiles =
    if builtins.pathExists patchDir then
      lib.sort lib.lessThan (
        builtins.filter (lib.hasSuffix ".patch") (builtins.attrNames (builtins.readDir patchDir))
      )
    else
      throw ''
        photonicat2: no patch series for Linux ${series} (kernel ${kernel.version}).
        Supported series: ${lib.concatStringsSep ", " supported}.
        Pick one of those with hardware.photonicat2.kernel, or port the patches.
      '';

  boardPatches = map (name: {
    name = "photonicat2-${lib.removeSuffix ".patch" name}";
    patch = patchDir + "/${name}";
  }) patchFiles;

in
kernel.override (old: {
  kernelPatches = (old.kernelPatches or [ ]) ++ boardPatches;

  # Only the drivers this board can use; see linux-config.nix.
  defconfig = "defconfig";
  autoModules = false;

  # Where nixpkgs' common config already decides (e.g. DRM=y), it wins.
  # The generated software list is optional: an option it names may not
  # exist in this series.
  structuredExtraConfig =
    (old.structuredExtraConfig or { })
    // lib.mapAttrs (_: lib.mkDefault) (
      lib.mapAttrs (_: v: lib.kernel.option (if v == "y" then lib.kernel.yes else lib.kernel.module)) (
        (import ./linux-config-software.nix).${series} or { }
      )
      // import ./linux-config.nix { inherit lib series; }
    );

  # nixpkgs' common config sets sub-options of drivers we leave out (e.g.
  # 8139TOO_PIO), which kconfig reports as unused. Our own options are
  # verified by the kernel-config-* flake checks instead.
  ignoreConfigErrors = true;
})
