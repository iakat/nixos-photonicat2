# Runs on your PC: flash an image to the Photonicat 2 eMMC over USB while
# the board is in Maskrom mode. Uses Armbian's RK3576 USB loader.
{
  writeShellApplication,
  rkdeveloptool,
  zstd,
  coreutils,
  rk3576-blobs,
}:

writeShellApplication {
  name = "photonicat2-maskrom-flash";
  runtimeInputs = [
    rkdeveloptool
    zstd
    coreutils
  ];
  text = ''
    img="''${1:?usage: photonicat2-maskrom-flash <image.img[.zst]>}"

    echo "Looking for a Rockchip device in Maskrom mode..."
    if ! rkdeveloptool ld | grep -q Maskrom; then
      rkdeveloptool ld || true
      echo "No device in Maskrom mode. Connect the board's USB-C (OTG) port and enter Maskrom." >&2
      exit 1
    fi

    tmp=""
    cleanup() { [[ -n "$tmp" ]] && rm -f "$tmp"; }
    trap cleanup EXIT
    case "$img" in
      *.zst)
        tmp=$(mktemp --suffix=.img)
        echo "Decompressing $img..."
        zstd -dc "$img" > "$tmp"
        img="$tmp"
        ;;
    esac

    echo "Loading USB loader..."
    rkdeveloptool db ${rk3576-blobs.USB_LOADER}
    sleep 1
    echo "Writing $img to eMMC (LBA 0)..."
    rkdeveloptool wl 0 "$img"
    echo "Resetting device..."
    rkdeveloptool rd
    echo "Done."
  '';
}
