# Photonicat 2 PMU driver (battery, charger, RTC, fan, LEDs, power button).
# Armbian installs it as DKMS (extension photonicat-pm); here it is a normal
# out-of-tree module built against the configured kernel.
{
  lib,
  stdenv,
  fetchFromGitHub,
  kernel,
  kernelModuleMakeFlags ? kernel.makeFlags,
}:

stdenv.mkDerivation (finalAttrs: {
  pname = "photonicat-pm";
  version = "1.1.0";

  src = fetchFromGitHub {
    owner = "HackingGate";
    repo = "photonicat-pm";
    tag = "v${finalAttrs.version}";
    hash = "sha256-yAnf+u+YutWU59xl4wtxEnvdzm1J75xDsY2Qu8Q9b3g=";
  };

  sourceRoot = "${finalAttrs.src.name}/src";

  # Linux 7.x: the device_node variant became *_child_cooling_device_register
  # (the old name now takes a u32 cooling-device id). Follow the headers.
  postPatch = ''
    if grep -q devm_thermal_of_child_cooling_device_register \
        ${kernel.dev}/lib/modules/${kernel.modDirVersion}/source/include/linux/thermal.h; then
      substituteInPlace pcat-pm-fan.c \
        --replace-fail devm_thermal_of_cooling_device_register devm_thermal_of_child_cooling_device_register
    fi
  '';

  nativeBuildInputs = kernel.moduleBuildDependencies;
  hardeningDisable = [
    "pic"
    "format"
  ];

  makeFlags = kernelModuleMakeFlags ++ [
    "KDIR=${kernel.dev}/lib/modules/${kernel.modDirVersion}/build"
    "INSTALL_MOD_PATH=${placeholder "out"}"
    "INSTALL_MOD_DIR=extra"
  ];

  postInstall = ''
    install -Dm444 ../doc/pcat-pm-ctl.4 $out/share/man/man4/pcat-pm-ctl.4
  '';

  meta = {
    description = "Photonicat 2 power management unit driver";
    homepage = "https://github.com/HackingGate/photonicat-pm";
    license = lib.licenses.gpl2Plus;
    platforms = [ "aarch64-linux" ];
  };
})
