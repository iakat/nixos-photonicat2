# Photonicat 2 kernel: a nixpkgs kernel + the Armbian rockchip64 patches the
# board needs for its kernel series + the board DTS.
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

  isSeven = lib.versionAtLeast series "7.0";
in
kernel.override (old: {
  kernelPatches = (old.kernelPatches or [ ]) ++ boardPatches;

  structuredExtraConfig =
    with lib.kernel;
    (old.structuredExtraConfig or { })
    // {
      # RK3576 PWMv4 (backlight, USB hub pinctrl, fan) — added by the patch set.
      MFD_ROCKCHIP_MFPWM = module;
      PWM_ROCKCHIP_V4 = module;
      COUNTER = module;
      ROCKCHIP_PWM_CAPTURE = module;

      # The photonicat-pm PMU driver is a serdev device on uart10.
      SERIAL_DEV_BUS = yes;
      SERIAL_DEV_CTRL_TTYPORT = yes;

      # Onboard GL3523 USB hub (usb5e3,610/620) power/reset sequencing; the
      # USB hub watchdog rebinds through this driver.
      USB_ONBOARD_DEV = module;

      # Storage/boot path: eMMC (sdhci-of-dwcmshc), SD (dw_mmc), NVMe on PCIe.
      MMC_SDHCI_OF_DWCMSHC = lib.mkDefault module;
      MMC_DW_ROCKCHIP = lib.mkDefault module;
      PCIE_ROCKCHIP_DW_HOST = lib.mkDefault yes;
      PHY_ROCKCHIP_NANENG_COMBO_PHY = lib.mkDefault module;
    }
    // lib.optionalAttrs isSeven {
      # RK3576 NPU via the upstream "rocket" accel driver + rk3576-npu-v14.
      DRM_ACCEL = yes;
      DRM_ACCEL_ROCKET = module;
    };

  # ignoreConfigErrors stays false: an option that stops applying on a new
  # point release must break the build, not boot a kernel without e.g. PWM.
})
