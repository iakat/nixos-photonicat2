# Bootable raw disk image for the Photonicat 2, for an SD card or the eMMC.
#
# Both are the same layout: U-Boot at 32 KiB (Armbian's write_uboot_platform),
# a small unused FAT partition that sd-image.nix requires, and an ext4 root
# with /boot/extlinux. They differ only in filesystem labels, so a system on
# the SD card and one on the eMMC never mount each other's partitions.
{
  config,
  lib,
  pkgs,
  modulesPath,
  ...
}:

let
  cfg = config.hardware.photonicat2.image;
  labels = {
    sd = {
      root = "NIXOS_SD";
      firmware = "FW_SD";
    };
    emmc = {
      root = "NIXOS_EMMC";
      firmware = "FW_EMMC";
    };
  };
in
{
  imports = [
    "${modulesPath}/installer/sd-card/sd-image.nix"
    ./photonicat2.nix
  ];

  options.hardware.photonicat2.image = {
    target = lib.mkOption {
      type = lib.types.enum [
        "sd"
        "emmc"
      ];
      default = "sd";
      description = "Which medium the image is labelled for.";
    };
    name = lib.mkOption {
      type = lib.types.str;
      default = "nixos-photonicat2";
      description = "Image file name prefix; target, kernel and version are appended.";
    };
  };

  config = {
    hardware.photonicat2.enable = true;

    # A fresh image starts at the current release, like the NixOS installers.
    system.stateVersion = lib.mkDefault lib.trivial.release;

    # sd-image.nix turns this on to make a generic image boot anywhere; this
    # image is board specific and lists its own initrd modules.
    hardware.enableAllHardware = lib.mkForce false;

    boot.initrd.availableKernelModules = [
      "usbhid"
      "hid_generic"
    ];

    # sd-image.nix sets its own name at normal priority.
    image.baseName = lib.mkForce "${cfg.name}-${cfg.target}-${config.hardware.photonicat2.kernel}-${config.system.nixos.label}";

    sdImage = {
      rootVolumeLabel = labels.${cfg.target}.root;
      firmwarePartitionName = labels.${cfg.target}.firmware;
      # u-boot-rockchip.bin spans 32 KiB .. ~9.2 MiB; keep partitions clear of it.
      firmwarePartitionOffset = 16;
      firmwareSize = 16;
      populateFirmwareCommands = "";
      populateRootCommands = ''
        mkdir -p ./files/boot
        ${config.boot.loader.generic-extlinux-compatible.populateCmd} -c ${config.system.build.toplevel} -d ./files/boot
      '';
      postBuildCommands = ''
        dd if=${pkgs.photonicat2.uboot}/u-boot-rockchip.bin of=$img bs=32k seek=1 conv=notrunc
      '';
    };

    environment.systemPackages = [ pkgs.photonicat2.flash-tools ];
  };
}
