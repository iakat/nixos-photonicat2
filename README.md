# nixos-photonicat2

> [!WARNING]
> **ngl this whole repo was vibecoded by a clanker** 🤖 (Claude, an AI). no cap,
> (humans note: it works tho (im booting it off a microSD))
> it's hardware enablement for a niche board, so expect jank fr fr. read the
> code before you flash anything, keep a way to recover through Maskrom, and if
> it bricks your vibe (or your eMMC) that's on you bestie. bug reports and PRs
> from humans with the actual hardware are lowkey what makes this legit.

NixOS support for the **Ariaboard Photonicat 2** (Rockchip RK3576), as a flake
targeting `nixos-unstable`. It reuses Armbian's board support:

| Piece | Source (Armbian `armbian/build`) | Here |
|---|---|---|
| U-Boot | mainline **v2026.04** + `board_photonicat2` patch + defconfig, binman `u-boot-rockchip.bin` | `pkgs/uboot.nix`, `patches/u-boot/` |
| Boot blobs | DDR **v1.08** (v1.09+ broke RK3576 boots, armbian/build#8596, #8600), BL31 v1.20 | `pkgs/rk3576-blobs.nix` (pinned `armbian/rkbin`) |
| Kernel | `rockchip64-6.18` / `rockchip64-7.3` RK3576 patches + `rk3576-photonicat2.dts` | `pkgs/linux.nix`, `patches/linux/<series>/`, `dts/` |
| PMU driver | `photonicat-pm` extension (DKMS) | `pkgs/photonicat-pm.nix` (kernel module) |
| Wi-Fi/BT | `radxa-aic8800` extension, `AIC8800_TYPE=usb` | `pkgs/aic8800.nix` (module + firmware) |
| USB hub fix | `photonicat-usb-hub-watchdog` service + timer | `pkgs/usb-hub-watchdog.nix`, NixOS module |
| U-Boot btrfs | `uboot-btrfs` extension | `CONFIG_CMD_BTRFS` in `pkgs/uboot.nix` |

## Kernels

| `hardware.photonicat2.kernel` | Linux | Notes |
|---|---|---|
| `"lts"` (default) | **6.18** (latest LTS) | Armbian's `current` patch set: PWMv4, dw_mmc v2 tuning, pmdomain always-on, dma-coherent PCIe/GMAC |
| `"latest"` | **7.3** (latest mainline) | Armbian's `edge` RK3576 set: PWMv4 v5, VOP2 fixes, eMMC DLL tap calibration, **NPU** (rocket + rk3576-npu-v14), GPU power-domain supply fix |

Armbian does not ship a Photonicat 2 DTS for 7.x; this flake carries the 6.18
DTS forward and adds `dts/rk3576-photonicat2-7.x.dtsi`, which:

* feeds `vdd_gpu_s0` to the GPU power domain, so a deferred panfrost probe
  doesn't hit a dead domain and SError-panic,
* enables both NPU cores, powered from `vdd_npu_s0`.

Both kernel series are pinned (`linux_6_18`, `linux_7_3`) rather than
following `linux_latest`. When nixpkgs' `linux_latest` moves to a new series,
the `kernel-latest` flake check fails, saying the patches need porting.

### Trimmed kernel config

Hardware drivers are trimmed to this board; the software side is kept whole.

* **Hardware** (`pkgs/linux-config.nix`): the arm64 defconfig with every SoC
  platform except Rockchip switched off, the drivers for every enabled
  device-tree node, plus what plugs into the board: NVMe, 5G/LTE modems (USB,
  MHI, T7xx), common PCIe/USB Wi-Fi (MT7921/MT7925, ath9k, ath11k/12k,
  RTW88/89, Intel) and Bluetooth, USB serial/Ethernet/storage/audio.
* **Software** (`pkgs/linux-config-software.nix`, generated): everything
  nixpkgs' stock kernel enables under `net/` (netfilter, nftables, ipset,
  IPVS, IPsec/xfrm, qdiscs, bridge, WireGuard, PPP, ...), `crypto/` and the
  arm64 crypto extensions, keyrings, device mapper and md (LUKS, integrity,
  verity, RAID, cache) and dma-buf heaps.
* **Kubernetes** (also `linux-config.nix`): what Cilium, kube-proxy
  (nftables, iptables-nft and IPVS modes), containerd and the usual add-ons
  need on top of that: kprobe/fprobe/kernel headers for
  Tetragon/bcc/bpftrace, iSCSI,
  NVMe/TCP, Ceph RBD/CephFS for Longhorn/Rook/OpenEBS, vhost/VFIO for
  Kata/KubeVirt.

That drops roughly 5,000 hardware modules nixpkgs builds for every other
arm64 machine, so the kernel builds in a fraction of the time. The
`kernel-config-*` flake checks verify that every hardware driver listed in
`linux-config.nix` really ends up in the generated `.config`.

Regenerate the software list when bumping a kernel series:

```sh
python3 scripts/gen-linux-config-software.py \
  <stock 6.18 .config> <linux-6.18 tree> <stock 7.3 .config> <linux-7.3 tree> \
  > pkgs/linux-config-software.nix
```

(The script's header shows how to get nixpkgs' stock config.)

Missing a driver? Add it from your own configuration:

```nix
boot.kernelPatches = [{
  name = "my-drivers";
  patch = null;
  structuredExtraConfig = with lib.kernel; { USB_SERIAL_MOS7840 = module; };
}];
```

That builds your own kernel (no binary cache). If it is something others
would want too, a PR adding it to `pkgs/linux-config.nix` is welcome.

## What's in the flake

```
nixosModules.default         hardware.photonicat2.* (use this in your config)
nixosModules.image           disk image builder (SD or eMMC)
nixosModules.example         examples/full.nix: SSH, mDNS, Bluetooth, every board feature
overlays.default             pkgs.photonicat2.{uboot, linuxPackages_lts, linuxPackages_latest, ...}

packages.<build-system>.
  sd-image-{lts,latest}            SD-card image, NixOS installer profile (.img.zst)
  emmc-image-{lts,latest}          eMMC image, NixOS installer profile
  example-sd-image-{lts,latest}    SD-card image of examples/full.nix (SSH ready)
  example-emmc-image-{lts,latest}  eMMC image of examples/full.nix
  uboot                      u-boot-rockchip.bin, idbloader.img, u-boot.itb
  kernel-{lts,latest}
  photonicat-pm-{lts,latest}, aic8800-usb-{lts,latest}
  rk3576-blobs, usb-hub-watchdog, flash-tools

apps.<system>.maskrom-flash  flash the eMMC over USB from your PC

nixosConfigurations.photonicat2-[example-]{sd,emmc}-image-{lts,latest}[-cross]
```

`<build-system>` is the machine you build **on**. Everything targets
aarch64: `aarch64-linux` builds natively; `x86_64-linux` cross-compiles. The
`-cross` NixOS configurations build on x86_64.

## Binary cache

CI publishes a signed Nix binary cache containing only this flake's own
packages: both kernels (all outputs), photonicat-pm, aic8800 (driver and
firmware), U-Boot, the blobs and the small tools. Everything else already
comes from cache.nixos.org.

```
substituters      = https://iakat.github.io/nixos-photonicat2
trusted-public-keys = iakat-photonicat2-1:gQXiF6ErJk8QUE2J9ViOSou3C3zXZt2kZSFhSoc/eIo=
```

* `nix build` on this flake: Nix offers the cache from the flake's `nixConfig`;
  answer yes, or pass `--accept-flake-config`.
* On a NixOS system: `hardware.photonicat2.binaryCache.enable = true;` adds
  it to `nix.settings`. The example image has it on, so `nixos-rebuild` on the
  board doesn't compile kernels.
* Hits need the same nixpkgs as this flake's `flake.lock`. If you set
  `inputs.photonicat2.inputs.nixpkgs.follows = "nixpkgs"`, the kernel is
  built from *your* nixpkgs and won't be in the cache. Only native
  `aarch64-linux` builds are cached, not the x86_64 cross builds.

How it is hosted: GitHub Pages (branch `nix-cache`) serves `nix-cache-info`
and the small `.narinfo` files. Each `.narinfo` points at its NAR by absolute
URL, as an asset of a monthly `nix-cache-YYYY-MM` release. Pages therefore
redirects to release files, and never comes near its size limits. Nothing is
ever deleted.

Setup (once):

1. The repository must be **public**. Nix fetches anonymously, and private
   Pages and release assets need authentication.
2. Add the signing key as the Actions secret `NIX_SIGNING_KEY` (*Settings →
   Secrets and variables → Actions*). Its public half is
   `.github/cache-public-key`.
3. After the first `Build` run has created the `nix-cache` branch:
   *Settings → Pages → Deploy from a branch → `nix-cache` / (root)*.

Without the secret, the workflow still builds everything but doesn't publish.

To rotate the key: generate one with `nix key generate-secret --key-name
iakat-photonicat2-2`, update the secret, `.github/cache-public-key` and
`nixConfig` in `flake.nix`. Old paths stay signed by the old key, so keep the
old public key in `extra-trusted-public-keys` as well.

## Building images

Requires Nix or [Lix](https://lix.systems) with flakes enabled.

```sh
# On an aarch64-linux machine (native, uses cache.nixos.org):
nix build .#sd-image-lts            # or sd-image-latest, emmc-image-lts, emmc-image-latest

# On x86_64-linux (cross-compiled; the kernel takes a while):
nix build .#packages.x86_64-linux.sd-image-lts

ls result/sd-image/
# nixos-photonicat2-sd-lts-<version>.img.zst
```

Prebuilt images come from GitHub Actions (see [CI](#ci)): every run publishes
a release with all images, so grab the newest one from the Releases page.

### Quick test: the example image

`examples/full.nix` is a complete system with everything turned on:

* all board options (`kernel = "latest"` for the NPU, PMU with the power
  button wired to logind, Wi-Fi, USB hub watchdog, serial console),
* OpenSSH, Avahi/mDNS (`photonicat2.local`), NetworkManager, Bluetooth,
  zram swap,
* `lm_sensors`, `i2c-tools`, `usbutils`, `pciutils`, `ethtool`, `iw`,
  `mmc-utils`, `dtc`, `htop`, `cpupower`.

```sh
nix build .#example-sd-image-latest     # or grab it from the CI artifacts
zstdcat result/sd-image/*.img.zst | sudo dd of=/dev/sdX bs=4M conv=fsync status=progress
# boot it with Ethernet plugged in, then:
ssh pcat@photonicat2.local              # password: photonicat
```

The password expires on first boot, so the first login makes you choose a new
one. Then add your SSH key and turn off `PasswordAuthentication`. To start
your own config from it, copy `examples/full.nix` or import
`nixosModules.example`.

### SD image vs eMMC image

Both images share one layout: U-Boot at 32 KiB, a small unused FAT partition
from 16 MiB, then the ext4 root with `/boot/extlinux`. They differ only in
filesystem labels (`NIXOS_SD`/`FW_SD` vs `NIXOS_EMMC`/`FW_EMMC`). So a system
booted from SD never mounts the eMMC's root, or the reverse.

The root partition grows to fill the medium on first boot.

## Installing

### 1. SD card

```sh
zstdcat nixos-photonicat2-sd-lts-*.img.zst | sudo dd of=/dev/sdX bs=4M conv=fsync status=progress
```

Insert the card and power on. Console: HDMI (`tty1`) and the debug UART
(`ttyS0`, **1500000** baud). The image uses the standard NixOS installer
profile: user `nixos`, auto-login on the console, passwordless `sudo`, and
NetworkManager (`nmtui`) for networking. `sshd` runs, but you can only log in
once you set a password with `passwd` or add a key to
`~/.ssh/authorized_keys`.

> Rockchip boot ROMs generally try the eMMC before the SD card. If the eMMC
> already holds a bootloader (e.g. the factory OS), that one runs first. Its
> U-Boot may still find the SD card's extlinux. If it doesn't, flash the eMMC
> over USB instead (Maskrom, below).

### 2. eMMC, from a running SD system (recommended)

Boot the SD image, copy the eMMC image onto it (or download it there), then:

```sh
sudo photonicat2-flash-emmc nixos-photonicat2-emmc-lts-*.img.zst
sudo poweroff     # remove the SD card, power on
```

`photonicat2-flash-emmc` finds the eMMC (`/sys/block/mmcblk*/device/type ==
MMC`), refuses to run if it is mounted, asks for confirmation (`YES=1` skips
the prompt), and streams the image with `dd`.

### 3. eMMC, over USB from a PC (Maskrom)

Put the board in Maskrom mode (see Ariaboard's documentation for the
procedure) with its USB-C OTG port connected to your PC. Then:

```sh
nix run github:<you>/nixos-photonicat2#maskrom-flash -- nixos-photonicat2-emmc-lts-*.img.zst
```

This loads Armbian's `rk3576_spl_loader_v1.03.102.bin`, writes the image at LBA
0 with `rkdeveloptool`, and resets the board. You may need root or a udev rule
for USB access to the device (`2207:*`).

### Updating only U-Boot

On the board: `sudo photonicat2-flash-uboot [/dev/mmcblk0]`. That writes this
flake's `u-boot-rockchip.bin` at 32 KiB; with no argument it targets the eMMC.
By hand:

```sh
nix build .#uboot
sudo dd if=result/u-boot-rockchip.bin of=/dev/<disk> bs=32k seek=1 conv=notrunc,fsync
```

## Using it in your own NixOS configuration

```nix
# flake.nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    photonicat2 = {
      url = "github:<you>/nixos-photonicat2";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { nixpkgs, photonicat2, ... }: {
    nixosConfigurations.pcat = nixpkgs.lib.nixosSystem {
      modules = [
        photonicat2.nixosModules.default
        ./configuration.nix
        {
          nixpkgs.hostPlatform = "aarch64-linux";
          # Building from an x86_64 machine? Add:
          # nixpkgs.buildPlatform = "x86_64-linux";

          hardware.photonicat2 = {
            enable = true;
            kernel = "lts";              # or "latest"
            pmu.buttonMode = "input";    # let logind handle the power button
          };

          # Root filesystem of the image you flashed:
          fileSystems."/" = { device = "/dev/disk/by-label/NIXOS_EMMC"; fsType = "ext4"; };
        }
      ];
    };
  };
}
```

Then, on the board: `sudo nixos-rebuild switch --flake .#pcat`. From another
machine: `nixos-rebuild switch --flake .#pcat --target-host root@pcat`.

### Options

| Option | Default | Description |
|---|---|---|
| `hardware.photonicat2.enable` | `false` | Kernel, DTB, extlinux boot, initrd modules, firmware |
| `hardware.photonicat2.kernel` | `"lts"` | `"lts"` (6.18) or `"latest"` (7.3) |
| `hardware.photonicat2.serialConsole` | `true` | `console=ttyS0,1500000n8` (plus `tty1`) |
| `hardware.photonicat2.pmu.enable` | `true` | photonicat-pm: battery, charger, RTC, fan, LEDs, power button |
| `hardware.photonicat2.pmu.buttonMode` | `null` | `poweroff` / `input` / `ignore` (`null` = driver default `poweroff`) |
| `hardware.photonicat2.wifi.enable` | `true` | AIC8800 USB Wi-Fi + BT driver and firmware |
| `hardware.photonicat2.npu.enable` | `true` with the 7.x kernel | RK3576 NPU via the `rocket` driver; enables Mesa, whose Teflon TensorFlow Lite delegate is `${pkgs.mesa}/lib/libteflon.so` |
| `hardware.photonicat2.binaryCache.enable` | `false` | Add this flake's binary cache to `nix.settings` |
| `hardware.photonicat2.fm350.enable` | `false` | Fibocom FM350-GL 5G module over USB: connection service (see below) |
| `hardware.photonicat2.fm350.apn` | `""` | APN; empty keeps the module's stored one. Also `pdpType`, `auth.*`, `pinFile`, `interface` (`wwan0`), `routeMetric` (700), `extraAtCommands`, `atPort`, `debug` |
| `hardware.photonicat2.usbHubWatchdog.enable` | `true` | Rebind the onboard GL3523 hubs if a warm reboot half-attached them |
| `hardware.photonicat2.image.target` | `"sd"` | Image module only: `"sd"` or `"emmc"` labels |

Everything is set with `mkDefault` where it makes sense, so
`boot.kernelPackages`, the bootloader and friends can be overridden.

### Hardware notes

* **PMU** (`photonicat-pm`): battery and charger under
  `/sys/class/power_supply/`, RTC as `/dev/rtc0` (with `rtcwake` alarms), fan
  and board temperature through hwmon (`sensors` from `lm_sensors`), and LEDs/beeper under
  `/sys/kernel/photonicat-pm/`. See the
  [driver README](https://github.com/HackingGate/photonicat-pm).
* **Wi-Fi**: the AIC8800 driver opens firmware by absolute path rather than
  through `request_firmware()`. The package rewrites that path to its own
  store path, so no `/lib/firmware` is needed. The interface keeps the
  kernel's `wlanN` name, as on Armbian.
* **5G slot**: the M.2 B-key slot is wired to USB 3.0 only. Its power
  switch (GPIO0_C0) and RESET# (GPIO0_B7) are the `rfkill-usb-wwan` rfkill
  switch, as in photonicat's own DTS. `rfkill block wwan` cuts the module's
  power. W_DISABLE# (GPIO0_B5) is held high. Armbian's DTS hangs the power
  switch off the Wi-Fi rfkill instead.
* **Fibocom FM350-GL** (`fm350.enable`): over USB the module shows up as
  `0e8d:7127` (or `0e8d:7126`, depending on `AT+GTUSBMODE`). It has an RNDIS
  interface and serial ports, handled by mainline `rndis_host` and `option`.
  ModemManager only supports the PCIe flavour (`14c3:4d75`), so
  `photonicat2-fm350.service` does the job with AT commands. It unlocks the
  SIM (`pinFile`), sets the APN and attaches. Then it activates PDP context 1
  and puts the address, a default route (metric 700, so behind Ethernet and
  Wi-Fi) and DNS on `wwan0`. It reconnects when the network drops the
  session. If the module doesn't enumerate or stops answering, the service
  power-cycles the slot, which also fixes the module hanging after a warm
  reboot. It also runs ModemManager's FCC unlock when the radio refuses to
  switch on. ModemManager, NetworkManager and dhcpcd are told to leave the
  module alone.

  ```nix
  hardware.photonicat2.fm350 = {
    enable = true;
    apn = "internet";              # your carrier's APN
    # pinFile = "/etc/secrets/sim-pin";
  };
  ```

  ```sh
  photonicat2-fm350 status         # operator, technology, signal, addresses
  journalctl -u photonicat2-fm350 -f
  sudo systemctl stop photonicat2-fm350
  sudo photonicat2-fm350 at ATI 'AT+CSQ' 'AT+GTCCINFO?'
  sudo photonicat2-fm350 power-cycle
  ```

  IPv4 is configured from `AT+CGPADDR`, because the module runs no DHCP
  server. IPv6 comes from router advertisements (`accept_ra=2`). A module
  that enumerates on PCIe (`lspci` shows `14c3:4d75`) is not this path: use
  ModemManager with the `14c3` FCC unlock script.
* **NPU** (`latest` only): `/dev/accel/accel0` through the upstream `rocket`
  driver. Userspace is Mesa's Teflon TFLite delegate
  (`${pkgs.mesa}/lib/libteflon.so`).
* **KVM**: enabled in the kernel. The Cortex-A72/A53 cores have no VHE, so
  KVM runs in nVHE mode, and the GIC-400 limits guests to 8 vCPUs. It also
  needs the firmware to start Linux at EL2; check with
  `dmesg | grep -iE 'EL2|kvm'`, which should say "CPU: All CPU(s) started at
  EL2" and "Hyp mode initialized successfully". PCIe passthrough with VFIO
  needs an IOMMU in front of the PCIe controllers, which the RK3576 device
  tree doesn't describe.

## Development

```sh
nix develop                 # rkdeveloptool, dtc, ubootTools, zstd, act, actionlint, deadnix, statix
nix flake check             # evaluates every nixosConfiguration; runs deadnix + statix;
                            # fails if nixpkgs has a newer mainline series than we patch
nix fmt
```

### Refreshing patches from Armbian

1. Copy the RK3576 patches for the series from
   `armbian/build/patch/kernel/archive/rockchip64-<series>/` into
   `patches/linux/<series>/` with an ordering prefix (`0001-` …). Armbian
   applies them in alphabetical order. Prerequisites such as the pmdomain
   patches for 7.3 must come first.
2. Update `dts/rk3576-photonicat2.dts` from Armbian's `dt/` directory.
3. Regenerate the DTS patch (adds the DTS and its Makefile entry):

   ```sh
   scripts/gen-dts-patches.sh 7.3 /path/to/unpacked/linux-7.3.x
   ```

4. Add a new series by creating `patches/linux/<x.y>/` and pointing
   `linuxPackages_latest` in `overlay.nix` at `linux_<x>_<y>`.

## CI

| Workflow | Trigger | Does |
|---|---|---|
| `ci.yml` | push to `main`, PRs | `nix flake check` (all systems eval; lint and kernel-series checks) + formatting |
| `build.yml` | push to `main`, `v*` tags, PRs, manual | Board packages, images, binary cache and releases (below) |

`build.yml` compiles each kernel once per run, and not at all when it is
already cached:

```
board (lts, latest)                kernel + drivers + U-Boot → artifact
 ├─ images (kernel × profile)      4 parallel jobs import it, build SD + eMMC
 │   └─ release                    every image + SHA256SUMS + manifest.json
 └─ cache                          publish to the binary cache
```

Everything runs natively on `ubuntu-24.04-arm` and uses
`.github/actions/install-lix`, which installs Lix and adds this repo's own
binary cache as a substituter. On an x86_64 runner (or locally under
[`act`](https://github.com/nektos/act)) the board job cross-compiles instead.

Reuse between runs, in order:

1. **The binary cache** (once it is set up): an unchanged kernel is
   downloaded, not built.
2. **The Actions cache**: the board job saves its Nix store with
   [`cache-nix-action`](https://github.com/nix-community/cache-nix-action),
   one cache per kernel. Only our own builds are rooted under `.gcroots/`;
   everything else is garbage-collected before saving, since cache.nixos.org
   has it. Superseded caches for the same kernel are purged.

Runs on `main` and tags are never cancelled by a newer push (a kernel
compile would be thrown away); only superseded PR runs are.

Each successful run on `main` or a tag publishes a GitHub release. The
assets are every image, `SHA256SUMS` and `manifest.json` (commit, workflow
run, kernel versions, and each image's file name, size and SHA-256). The
notes list the images in a table.

* `v*` tag: a normal release for that tag.
* Anything else: a pre-release `build-<run number>` at that commit. Releases
  are never deleted automatically.

PRs build everything but publish nothing. Run it by hand from the Actions tab
(*Build → Run workflow*) and pick `lts`, `latest` or `both`.

Local test with `act`:

```sh
nix shell nixpkgs#act -c act workflow_dispatch -W .github/workflows/build.yml \
  -P ubuntu-24.04=catthehacker/ubuntu:act-24.04 \
  -P ubuntu-24.04-arm=catthehacker/ubuntu:act-24.04 \
  --input kernel=lts --artifact-server-path /tmp/act-artifacts
```

## Licenses

No license has been chosen yet for the Nix code in this repository. Kernel
and U-Boot patches keep their upstream licenses (GPL-2.0). The RK3576 DDR/BL31/USB-loader blobs are
Rockchip's (`unfreeRedistributableFirmware`), as is the AIC8800 firmware.
