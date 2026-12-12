# NixOS hardware module for the Ariaboard Photonicat 2 (Rockchip RK3576).
{
  config,
  lib,
  pkgs,
  utils,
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

    fm350 = {
      enable = lib.mkEnableOption ''
        a Fibocom FM350-GL 5G module in the M.2 slot, over USB: a service
        that brings the data connection up with AT commands on the module's
        RNDIS interface (ModemManager only handles the PCIe flavour), and
        power-cycles the slot when the module is missing or wedged. Status:
        `photonicat2-fm350 status`
      '';

      apn = lib.mkOption {
        type = lib.types.str;
        default = "";
        example = "internet";
        description = ''
          Access point name. Empty keeps whatever the module has stored, which
          is usually the network's default.
        '';
      };

      pdpType = lib.mkOption {
        type = lib.types.enum [
          "IP"
          "IPV6"
          "IPV4V6"
        ];
        default = "IPV4V6";
        description = "PDP type for the APN (only applied when `apn` is set).";
      };

      auth = {
        type = lib.mkOption {
          type = lib.types.enum [
            "none"
            "pap"
            "chap"
          ];
          default = "none";
          description = "APN authentication.";
        };
        username = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "APN user name.";
        };
        passwordFile = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          example = "/run/secrets/apn-password";
          description = "File holding the APN password (read at runtime, not copied to the store).";
        };
      };

      pinFile = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "/run/secrets/sim-pin";
        description = ''
          File holding the SIM PIN, if the SIM asks for one. A rejected PIN is
          tried only once, so a typo can't lock the SIM.
        '';
      };

      interface = lib.mkOption {
        type = lib.types.str;
        default = "wwan0";
        description = "Name for the module's RNDIS network interface.";
      };

      routeMetric = lib.mkOption {
        type = lib.types.int;
        default = 700;
        description = ''
          Metric of the default route through the modem. NetworkManager uses
          100 for Ethernet and 600 for Wi-Fi, so by default 5G is the fallback
          uplink.
        '';
      };

      defaultRoute = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Add a default route (and DNS routing domain `~.`) through the modem.";
      };

      dns = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Hand the network's DNS servers to systemd-resolved or resolvconf.";
      };

      extraAtCommands = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        example = [ "AT+GTACT=20,6,3,0" ];
        description = ''
          AT commands run once the SIM is unlocked, before the radio goes on
          (band or RAT locks and the like).
        '';
      };

      atPort = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "/dev/ttyUSB4";
        description = "AT command port. null: probe the module's serial ports.";
      };

      debug = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Log every AT command and response.";
      };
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

      (lib.mkIf cfg.fm350.enable (
        let
          m = cfg.fm350;
          fm350 = pkgs.photonicat2.fm350;
          args = lib.cli.toCommandLineGNU { } {
            inherit (m) apn interface;
            pdp-type = m.pdpType;
            auth = m.auth.type;
            username = m.auth.username;
            password-file = m.auth.passwordFile;
            pin-file = m.pinFile;
            metric = m.routeMetric;
            at-port = m.atPort;
            no-default-route = !m.defaultRoute;
            no-dns = !m.dns;
            extra-at = m.extraAtCommands;
          };
        in
        {
          # option (AT ports) and rndis_host load from the USB ids by
          # themselves; rfkill_gpio switches the slot's power.
          boot.kernelModules = [ "rfkill_gpio" ];

          environment.systemPackages = [ fm350 ];

          # Keep ModemManager off the module's serial ports and
          # NetworkManager/dhcpcd off its interface: the service owns both.
          services.udev.extraRules = ''
            ACTION!="remove", SUBSYSTEMS=="usb", ATTRS{idVendor}=="0e8d", ATTRS{idProduct}=="7126|7127", ENV{ID_MM_DEVICE_IGNORE}="1"
            ACTION!="remove", SUBSYSTEM=="net", SUBSYSTEMS=="usb", ATTRS{idVendor}=="0e8d", ATTRS{idProduct}=="7126|7127", ENV{NM_UNMANAGED}="1"
          '';
          networking.dhcpcd.denyInterfaces = [ m.interface ];

          systemd = {
            # Name the interface before anything else sees it.
            network.links."40-photonicat2-fm350" = {
              matchConfig = {
                Driver = "rndis_host";
                Property = [
                  "ID_VENDOR_ID=0e8d"
                  "ID_MODEL_ID=712[67]"
                ];
              };
              linkConfig.Name = m.interface;
            };
            network.networks."10-photonicat2-fm350" = lib.mkIf config.systemd.network.enable {
              matchConfig.Name = m.interface;
              linkConfig.Unmanaged = true;
            };

            services.photonicat2-fm350 = {
              description = "Fibocom FM350-GL 5G connection";
              wantedBy = [ "multi-user.target" ];
              # Let systemd-rfkill restore its saved state first; the service
              # unblocks the slot itself.
              after = [ "systemd-rfkill.service" ];
              path = [
                pkgs.iproute2
                config.systemd.package # resolvectl
              ]
              ++ lib.optional config.networking.resolvconf.enable config.networking.resolvconf.package;
              serviceConfig = {
                ExecStart = utils.escapeSystemdExecArgs (
                  [ (lib.getExe fm350) ] ++ lib.optional m.debug "--debug" ++ [ "run" ] ++ args
                );
                Restart = "always";
                RestartSec = "20s";
                # 3 = bad/missing SIM or PIN: retrying won't help (or locks the SIM).
                RestartPreventExitStatus = 3;
                RuntimeDirectory = "photonicat2-fm350";
                RuntimeDirectoryPreserve = true;
              };
              unitConfig.StartLimitIntervalSec = 0;
            };
          };
        }
      ))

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
