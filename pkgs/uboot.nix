# Mainline U-Boot for the Photonicat 2, following Armbian's board config:
# v2026.04 + the board DTS patch + its defconfig, binman producing
# u-boot-rockchip.bin (TPL = Rockchip DDR blob, SPL = mainline, BL31 = blob).
#
# Flash with: dd if=u-boot-rockchip.bin of=/dev/<disk> bs=32k seek=1 conv=notrunc
{
  lib,
  buildUBoot,
  fetchFromGitHub,
  rk3576-blobs,
}:

buildUBoot {
  version = "2026.04";
  src = fetchFromGitHub {
    owner = "u-boot";
    repo = "u-boot";
    tag = "v2026.04";
    # GitHub's on-demand archive for this repo times out (504) regularly;
    # a shallow clone doesn't.
    forceFetchGit = true;
    hash = "sha256-rRw3rtZYVmXYy22QJZY+wWymgxItzRi3axnrNt29ga4=";
  };

  defconfig = "photonicat2-rk3576_defconfig";
  extraPatches = [
    ../patches/u-boot/0001-add-photonicat2-board.patch
    ../patches/u-boot/0002-fix-btrfs-zstd-decompression.patch
  ];

  preConfigure = ''
    cp ${../patches/u-boot/photonicat2-rk3576_defconfig} configs/photonicat2-rk3576_defconfig
  '';

  # Armbian enables btrfs (extension uboot-btrfs); NixOS users regularly put
  # /boot on btrfs, so keep it.
  extraConfig = ''
    CONFIG_CMD_BTRFS=y
    CONFIG_FS_BTRFS=y
  '';

  env = {
    inherit (rk3576-blobs) BL31;
    ROCKCHIP_TPL = rk3576-blobs.TPL;
  };

  filesToInstall = [
    "u-boot-rockchip.bin"
    "idbloader.img"
    "u-boot.itb"
    ".config"
  ];

  extraMeta = {
    platforms = [ "aarch64-linux" ];
    license = [
      lib.licenses.gpl2Plus
      lib.licenses.unfreeRedistributableFirmware
    ];
  };
}
