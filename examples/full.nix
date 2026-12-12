# A complete Photonicat 2 system with every board feature turned on and SSH
# ready, for testing. Copy it into your own configuration as a starting point.
#
# First login: user `pcat`, password `photonicat`, over SSH or the console.
# The password is expired on first boot, so you must pick a new one before
# getting a shell. Find the board with `ssh pcat@photonicat2.local` (mDNS).
{
  config,
  lib,
  pkgs,
  ...
}:

{
  hardware.photonicat2 = {
    enable = true;
    kernel = lib.mkDefault "latest"; # 7.3: adds the NPU; "lts" for 6.18
    serialConsole = true;
    pmu = {
      enable = true;
      # Power button -> KEY_POWER -> logind (HandlePowerKey, default poweroff).
      buttonMode = "input";
    };
    wifi.enable = true;
    usbHubWatchdog.enable = true;
    # Fibocom FM350-GL in the 5G slot (USB): connection service, see README.
    # fm350 = {
    #   enable = true;
    #   apn = "internet";
    # };
    binaryCache.enable = true; # rebuild on the board without compiling the kernel
  };

  networking = {
    hostName = "photonicat2";
    networkmanager.enable = true; # both GbE ports, Wi-Fi via `nmtui`
  };

  # Reachable as photonicat2.local.
  services.avahi = {
    enable = true;
    nssmdns4 = true;
    openFirewall = true;
    settings.publish = {
      disable-publishing = false;
      publish-addresses = true;
    };
  };

  services.openssh = {
    enable = true;
    settings = {
      PermitRootLogin = "no";
      # Password login stays on so the expired first-boot password can be
      # changed over SSH. Add a key and set this to false for anything real.
      PasswordAuthentication = true;
      KbdInteractiveAuthentication = true;
    };
  };

  users.users.pcat = {
    isNormalUser = true;
    description = "Photonicat test user";
    extraGroups = [
      "wheel"
      "networkmanager"
      "dialout" # serial ports
    ];
    initialPassword = "photonicat";
    # openssh.authorizedKeys.keys = [ "ssh-ed25519 AAAA... you@host" ];
  };

  # Force a new password at the first login, once per installed image.
  systemd.services.photonicat2-expire-initial-password = {
    description = "Expire the example image's initial password";
    wantedBy = [ "multi-user.target" ];
    before = [ "sshd.service" ];
    unitConfig.ConditionPathExists = "!/var/lib/photonicat2-example/password-expired";
    serviceConfig = {
      Type = "oneshot";
      StateDirectory = "photonicat2-example";
    };
    script = ''
      ${lib.getExe' pkgs.shadow "passwd"} --expire pcat
      touch /var/lib/photonicat2-example/password-expired
    '';
  };

  hardware.bluetooth.enable = true; # AIC8800 BT (aic_btusb)
  zramSwap.enable = true;

  environment.systemPackages = with pkgs; [
    lm_sensors # PMU board temperature and fan speed
    i2c-tools
    usbutils
    pciutils
    ethtool
    iw
    mmc-utils
    dtc
    htop
    config.boot.kernelPackages.cpupower
  ];

  nix.settings.experimental-features = [
    "nix-command"
    "flakes"
  ];
}
