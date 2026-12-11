# NixOS hardware module for the Ariaboard Photonicat 2 (Rockchip RK3576).
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.hardware.photonicat2;
  kernelPackages =
    {
      lts = pkgs.photonicat2.linuxPackages_lts;
      latest = pkgs.photonicat2.linuxPackages_latest;
    }
    .${cfg.kernel};
  # Build the board's out-of-tree modules against whichever kernel is in use,
  # including one the user picked instead of ours.
  inherit (config.boot.kernelPackages.extend pkgs.photonicat2.kernelPackagesExtension)
    photonicat-pm
    aic8800-usb
    ;
in
{
  options.hardware.photonicat2 = {
    enable = lib.mkEnableOption "Ariaboard Photonicat 2 (RK3576) support";

    kernel = lib.mkOption {
      type = lib.types.enum [
        "lts"
        "latest"
      ];
      default = "lts";
      description = ''
        Kernel series with the board patches applied.
        `lts`: Linux 6.18 (what Armbian ships as "current").
        `latest`: Linux 7.3, the latest mainline release; also enables the
        NPU (rocket driver) and the GPU power-domain supply fix.
      '';
    };

    serialConsole = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Kernel console on the debug UART (ttyS0, 1500000 baud), next to tty1.";
    };

    pmu = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "photonicat-pm driver: battery, charger, RTC, fan, LEDs, power button.";
      };
      buttonMode = lib.mkOption {
        type = lib.types.nullOr (
          lib.types.enum [
            "poweroff"
            "input"
            "ignore"
          ]
        );
        default = null;
        example = "input";
        description = ''
          What the PMU power button does. `poweroff` (driver default) shuts
          down; `input` emits KEY_POWER so logind's HandlePowerKey applies;
          `ignore` only logs. null keeps the driver default.
        '';
      };
    };

    wifi.enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "AIC8800 USB Wi-Fi/Bluetooth driver and firmware for the onboard module.";
    };

    npu.enable = lib.mkOption {
      type = lib.types.bool;
      default = cfg.kernel == "latest";
      defaultText = lib.literalExpression ''config.hardware.photonicat2.kernel == "latest"'';
      description = ''
        Use the RK3576 NPU (2 cores, 6 TOPS) through the upstream "rocket"
        driver and Mesa's Teflon TensorFlow Lite delegate
        (`''${pkgs.mesa}/lib/libteflon.so`). Needs the 7.x kernel.
      '';
    };

    binaryCache.enable = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Use this flake's binary cache (prebuilt kernels, drivers and U-Boot,
        signed by the flake's CI). Hits only when your nixpkgs matches the
        flake's lock; otherwise things are built locally as usual.
      '';
    };

    usbHubWatchdog.enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Periodically rebind the onboard USB hubs if a warm reboot left them
        half-attached (Armbian's photonicat-usb-hub-watchdog).
      '';
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        nixpkgs.overlays = [ (import ../overlay.nix) ];

        boot = {
          kernelPackages = lib.mkDefault kernelPackages;

          loader.grub.enable = lib.mkDefault false;
          loader.generic-extlinux-compatible.enable = lib.mkDefault true;

          # The last console= becomes /dev/console (systemd's output).
          kernelParams = lib.optional cfg.serialConsole "console=ttyS0,1500000n8" ++ [ "console=tty1" ];

          # The defaults are PC drivers (ahci, sata_*, hid_*, ...) that the
          # board's trimmed kernel doesn't build; list what the board needs.
          initrd.includeDefaultModules = lib.mkDefault false;
          initrd.availableKernelModules = [
            "sdhci_of_dwcmshc" # eMMC
            "dw_mmc_rockchip" # SD card
            "mmc_block"
            "nvme"
            "phy_rockchip_naneng_combphy" # PCIe/USB3 PHY for NVMe
            "usb_storage"
            "uas"
            "xhci_plat_hcd"
            "dwc3"
            "onboard_usb_dev"
            "sd_mod"
            "usbhid" # keyboard in stage 1
            "hid_generic"
          ];
        };

        hardware = {
          deviceTree = {
            enable = true;
            name = "rockchip/rk3576-photonicat2.dtb";
          };
          enableRedistributableFirmware = lib.mkDefault true;
        };
      }

      (lib.mkIf cfg.binaryCache.enable {
        nix.settings = {
          substituters = [ "https://iakat.github.io/nixos-photonicat2" ];
          trusted-public-keys = [ (lib.fileContents ../.github/cache-public-key) ];
        };
      })

      (lib.mkIf cfg.pmu.enable {
        boot.extraModulePackages = [ photonicat-pm ];
        boot.extraModprobeConfig = lib.mkIf (cfg.pmu.buttonMode != null) ''
          options photonicat-pm button_mode=${cfg.pmu.buttonMode}
        '';
      })

      (lib.mkIf cfg.npu.enable {
        assertions = [
          {
            assertion = lib.versionAtLeast config.boot.kernelPackages.kernel.version "7.0";
            message = "hardware.photonicat2.npu.enable needs the 7.x kernel (hardware.photonicat2.kernel = \"latest\").";
          }
        ];
        # rocket autoloads from the DT; /dev/accel/* is group render (systemd).
        boot.kernelModules = [ "rocket" ];
        hardware.graphics.enable = true; # Mesa, which ships libteflon.so
      })

      (lib.mkIf cfg.wifi.enable {
        boot.extraModulePackages = [ aic8800-usb ];
        hardware.firmware = [ aic8800-usb.firmware ];
        # Keep the kernel's wlanN name for the AIC8800 like Armbian does
        # (50-radxa-aic8800.link); otherwise udev names it after the USB path.
        systemd.network.links."50-aic8800" = {
          matchConfig = {
            OriginalName = "wlan*";
            Driver = "usb";
          };
          linkConfig.NamePolicy = "kernel";
        };
      })

      (lib.mkIf cfg.usbHubWatchdog.enable {
        systemd.services.photonicat2-usb-hub-watchdog = {
          description = "Photonicat 2 USB hub watchdog";
          unitConfig = {
            ConditionPathExists = [
              "/sys/bus/platform/drivers/onboard-usb-dev/unbind"
              "/sys/bus/platform/drivers/onboard-usb-dev/bind"
            ];
          };
          serviceConfig = {
            Type = "oneshot";
            ExecStart = lib.getExe pkgs.photonicat2.usb-hub-watchdog;
            TimeoutStartSec = "120s";
          };
        };
        systemd.timers.photonicat2-usb-hub-watchdog = {
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnBootSec = "20s";
            OnUnitActiveSec = "2min";
            AccuracySec = "1s";
          };
        };
      })
    ]
  );
}
