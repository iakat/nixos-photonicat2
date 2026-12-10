# On-device helpers:
#   photonicat2-flash-uboot [disk]       write this flake's U-Boot to a disk
#   photonicat2-flash-emmc <img[.zst]>   write a whole image to the eMMC
{
  symlinkJoin,
  writeShellApplication,
  coreutils,
  util-linux,
  zstd,
  uboot,
}:

let
  findEmmc = ''
    find_emmc() {
      local dev
      for dev in /sys/block/mmcblk*; do
        [[ -e "$dev/device/type" ]] || continue
        if [[ "$(cat "$dev/device/type")" == "MMC" ]]; then
          echo "/dev/''${dev##*/}"
          return 0
        fi
      done
      echo "no eMMC found" >&2
      return 1
    }

    confirm() {
      local disk="$1"
      if findmnt -rno SOURCE | grep -q "^$disk"; then
        echo "refusing: a partition of $disk is mounted (are you running from it?)" >&2
        exit 1
      fi
      if [[ "''${YES:-}" != 1 ]]; then
        read -r -p "This overwrites $disk. Type 'yes' to continue: " answer
        [[ "$answer" == yes ]] || exit 1
      fi
    }
  '';

  flashUboot = writeShellApplication {
    name = "photonicat2-flash-uboot";
    runtimeInputs = [
      coreutils
      util-linux
    ];
    text = ''
      ${findEmmc}
      disk="''${1:-$(find_emmc)}"
      [[ -b "$disk" ]] || { echo "not a block device: $disk" >&2; exit 1; }
      if [[ "''${YES:-}" != 1 ]]; then
        read -r -p "Write U-Boot to $disk at 32 KiB? Type 'yes' to continue: " answer
        [[ "$answer" == yes ]] || exit 1
      fi
      dd if=${uboot}/u-boot-rockchip.bin of="$disk" bs=32k seek=1 conv=notrunc,fsync status=progress
      echo "U-Boot written to $disk"
    '';
  };

  flashEmmc = writeShellApplication {
    name = "photonicat2-flash-emmc";
    runtimeInputs = [
      coreutils
      util-linux
      zstd
    ];
    text = ''
      ${findEmmc}
      img="''${1:?usage: photonicat2-flash-emmc <image.img[.zst]> [disk]}"
      disk="''${2:-$(find_emmc)}"
      [[ -b "$disk" ]] || { echo "not a block device: $disk" >&2; exit 1; }
      confirm "$disk"
      case "$img" in
        *.zst) zstd -dc "$img" ;;
        *) cat "$img" ;;
      esac | dd of="$disk" bs=4M conv=fsync status=progress
      sync
      echo "Done. Remove the SD card and reboot to boot from $disk."
    '';
  };
in
symlinkJoin {
  name = "photonicat2-flash-tools";
  paths = [
    flashUboot
    flashEmmc
  ];
}
