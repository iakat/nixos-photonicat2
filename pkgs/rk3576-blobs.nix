# Rockchip RK3576 boot blobs, pinned to the pair Armbian validated for the
# Photonicat 2 (config/sources/families/include/rockchip64_common.inc).
#
# nixpkgs' rkbin ships DDR v1.13, but Armbian pins v1.08 because v1.09+
# caused boot failures on several RK3576 boards (armbian/build #8596, #8600).
{
  lib,
  fetchurl,
  runCommand,
}:

let
  rev = "98f106532c684c1741c10d027566bfd3662a4698"; # armbian/rkbin
  fetchBlob =
    path: hash:
    fetchurl {
      url = "https://raw.githubusercontent.com/armbian/rkbin/${rev}/${path}";
      inherit hash;
    };

  ddr = fetchBlob "rk35/rk3576_ddr_lp4_2112MHz_lp5_2736MHz_v1.08.bin" "sha256-dAPPFmPUsMnXxpIBTghS5g8NOXcgnsdfp1XCk/VOLVA=";
  bl31 = fetchBlob "rk35/rk3576_bl31_v1.20.elf" "sha256-NPh19sxP0qYz4I3L6fTwMd35Whv21errdiGsdQ2ZfKw=";
  # Maskrom USB loader for rkdeveloptool (Armbian's ROCKUSB_BLOB).
  usbLoader = fetchBlob "rk35/rk3576_spl_loader_v1.03.102.bin" "sha256-dErxXxf70ISbvXXOcfT6eDTVX/sqyuigXTqvlbh1Sv8=";
in
runCommand "rk3576-blobs-armbian"
  {
    passthru = {
      TPL = "${ddr}";
      BL31 = "${bl31}";
      USB_LOADER = "${usbLoader}";
    };
    meta = {
      description = "Rockchip RK3576 DDR init (TPL) and BL31 blobs as used by Armbian";
      homepage = "https://github.com/armbian/rkbin";
      license = lib.licenses.unfreeRedistributableFirmware;
      platforms = lib.platforms.all;
    };
  }
  ''
    install -Dm444 ${ddr} $out/rk3576_ddr_lp4_2112MHz_lp5_2736MHz_v1.08.bin
    install -Dm444 ${bl31} $out/rk3576_bl31_v1.20.elf
    install -Dm444 ${usbLoader} $out/rk3576_spl_loader_v1.03.102.bin
  ''
