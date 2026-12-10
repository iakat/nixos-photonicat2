# AIC8800 USB Wi-Fi + Bluetooth driver and firmware (Photonicat 2 onboard
# Wi-Fi), from Radxa's packaging, which carries the kernel-compat patches
# (debian/patches) Armbian relies on (extension radxa-aic8800, type usb).
#
# The driver reads firmware with filp_open() from a hard-coded directory
# instead of request_firmware(), so /lib/firmware paths are rewritten to this
# package's own store path; no /lib/firmware is needed on NixOS.
{
  lib,
  stdenv,
  fetchFromGitHub,
  kernel,
  kernelModuleMakeFlags ? kernel.makeFlags,
  quilt,
}:

stdenv.mkDerivation {
  pname = "aic8800-usb";
  version = "5.0-unstable-2026-12-10";

  src = fetchFromGitHub {
    owner = "radxa-pkg";
    repo = "aic8800";
    rev = "5a7b23b5e0b4f984718dedfa92bb4d85fa94be73";
    hash = "sha256-F/j0bSJ4LSeIALufni8xbg1R5epdvpX4SN3tV085bg8=";
  };

  outputs = [
    "out"
    "firmware"
  ];

  nativeBuildInputs = kernel.moduleBuildDependencies ++ [ quilt ];
  hardeningDisable = [
    "pic"
    "format"
  ];

  postPatch = ''
    QUILT_PATCHES=debian/patches quilt push -a --quiltrc=/dev/null

    grep -rl '/lib/firmware' src/USB/driver_fw/drivers | while read -r f; do
      substituteInPlace "$f" --replace-quiet '"/lib/firmware' "\"$firmware/lib/firmware"
    done
  '';

  # Build like the DKMS config does: one kbuild invocation per module dir.
  buildPhase = ''
    runHook preBuild
    for d in src/USB/driver_fw/drivers/aic8800 src/USB/driver_fw/drivers/aic_btusb; do
      make -j$NIX_BUILD_CORES ${lib.escapeShellArgs kernelModuleMakeFlags} \
        -C ${kernel.dev}/lib/modules/${kernel.modDirVersion}/build \
        M=$PWD/$d modules
    done
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    moddir=$out/lib/modules/${kernel.modDirVersion}/extra/aic8800
    install -Dm444 -t $moddir \
      src/USB/driver_fw/drivers/aic8800/aic_load_fw/aic_load_fw.ko \
      src/USB/driver_fw/drivers/aic8800/aic8800_fdrv/aic8800_fdrv.ko \
      src/USB/driver_fw/drivers/aic_btusb/aic_btusb.ko

    mkdir -p $firmware/lib/firmware/aic8800_fw/USB
    cp -r src/USB/driver_fw/fw/* $firmware/lib/firmware/aic8800_fw/USB/
    runHook postInstall
  '';

  meta = {
    description = "AIC8800 USB Wi-Fi/Bluetooth driver and firmware (Radxa packaging)";
    homepage = "https://github.com/radxa-pkg/aic8800";
    license = [
      lib.licenses.gpl2Only
      lib.licenses.unfreeRedistributableFirmware
    ];
    platforms = [ "aarch64-linux" ];
  };
}
