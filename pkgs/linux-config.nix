# Kernel configuration trimmed to the Photonicat 2.
#
# nixpkgs' generic kernel turns every driver it can into a module
# (autoModules), for every arm64 SoC and every PCI/USB device. That takes
# hours on a 4-core CI runner. Instead we start from the arm64 defconfig with
# every platform but Rockchip switched off, keep nixpkgs' common NixOS config
# (systemd, cgroups, filesystems, netfilter, ...) and add, as modules:
#
#   * the drivers for every enabled node of rk3576-photonicat2.dts
#   * what can sit on the board's buses: NVMe and 5G/Wi-Fi cards on the M.2
#     PCIe slots, 5G modems and common USB gadgets (serial, Ethernet, storage,
#     audio, Wi-Fi)
#
# Every driver set to m/y here is verified against the generated .config by
# the kernel-config-* flake checks. Missing something? Add it with
# boot.kernelPatches (see README).
{ lib, series }:

with lib.kernel;

let
  # Every arm64 platform except Rockchip. Optional, since the list changes
  # between releases.
  otherPlatforms = [
    "ACTIONS"
    "AIROHA"
    "ALPINE"
    "APPLE"
    "ARTPEC"
    "ASPEED"
    "AXIADO"
    "BCM2835"
    "BCMBCA"
    "BCM_IPROC"
    "BERLIN"
    "BITMAIN"
    "BLAIZE"
    "BRCMSTB"
    "BST"
    "CIX"
    "EXYNOS"
    "HISI"
    "INTEL_SOCFPGA"
    "K3"
    "KEEMBAY"
    "LAN969X"
    "LAYERSCAPE"
    "LG1K"
    "MA35"
    "MEDIATEK"
    "MESON"
    "MICROCHIP"
    "MMP"
    "MVEBU"
    "MXC"
    "NPCM"
    "PENSANDO"
    "QCOM"
    "REALTEK"
    "RENESAS"
    "S32"
    "SEATTLE"
    "SOPHGO"
    "SPARX5"
    "SPRD"
    "STM32"
    "SUNXI"
    "SYNQUACER"
    "TEGRA"
    "TESLA_FSD"
    "THUNDER"
    "THUNDER2"
    "UNIPHIER"
    "VEXPRESS"
    "VISCONTI"
    "XGENE"
    "ZYNQMP"
  ];

  m = option module;
  y = option yes;
in
lib.genAttrs (map (p: "ARCH_${p}") otherPlatforms) (_: option no)
// {
  ARCH_ROCKCHIP = yes;

  # RK3576 PWMv4 (backlight, USB hub pinctrl, fan), added by the patch set.
  MFD_ROCKCHIP_MFPWM = module;
  PWM_ROCKCHIP_V4 = module;
  COUNTER = module;
  ROCKCHIP_PWM_CAPTURE = module;

  # The photonicat-pm PMU driver is a serdev device on uart10.
  SERIAL_DEV_BUS = yes;
  SERIAL_DEV_CTRL_TTYPORT = yes;

  # Onboard GL3523 USB hub (usb5e3,610/620) power/reset sequencing; the USB
  # hub watchdog rebinds through this driver.
  USB_ONBOARD_DEV = module;

  # Boot path: eMMC (sdhci-of-dwcmshc), SD (dw_mmc), PCIe + its combo PHY.
  MMC_SDHCI_OF_DWCMSHC = module;
  MMC_DW_ROCKCHIP = module;
  PCIE_ROCKCHIP_DW_HOST = yes;
  PHY_ROCKCHIP_NANENG_COMBO_PHY = module;

  # The arm64 defconfig is for development boards; we don't want these.
  DRM_NOUVEAU = option no;
  DRM_RADEON = option no;
  DRM_AMDGPU = option no;
  DRM_XE = option no;
  DRM_I915 = option no;

  # --- SoC and board (enabled DT nodes) ---
  ROCKCHIP_PM_DOMAINS = yes;
  ROCKCHIP_IOMMU = yes;
  ROCKCHIP_GRF = y;
  ROCKCHIP_THERMAL = m;
  ROCKCHIP_SARADC = m;
  NVMEM_ROCKCHIP_OTP = m;
  HW_RANDOM_ROCKCHIP = m;
  DW_WATCHDOG = m;
  SPI_ROCKCHIP = m;
  SPI_SPIDEV = m; # micron,spi-authenta on spi1
  I2C_RK3X = y;
  MFD_RK8XX_I2C = y; # RK806 PMIC
  REGULATOR_RK808 = y;
  PINCTRL_RK805 = m;
  INPUT_RK805_PWRKEY = m;
  REGULATOR_PWM = m;
  REGULATOR_FIXED_VOLTAGE = y;
  CPUFREQ_DT = m;
  ARM_SCMI_PROTOCOL = y;
  ARM_SCMI_TRANSPORT_SMC = y;
  COMMON_CLK_SCMI = y;
  ARM_SCMI_CPUFREQ = m;
  PL330_DMA = y;
  SERIAL_8250_DW = y;
  RFKILL_GPIO = m;
  POWER_SUPPLY = yes;

  # Ethernet: two RGMII GMACs. The PHYs are generic C22 in the DT; carry the
  # usual suspects for RK3576 boards.
  STMMAC_ETH = m;
  STMMAC_PLATFORM = m;
  DWMAC_ROCKCHIP = m;
  MOTORCOMM_PHY = m;
  REALTEK_PHY = m;
  MAXLINEAR_GPHY = m;
  MICREL_PHY = m;
  LED_TRIGGER_PHY = y;

  # Storage.
  MMC_DW = m;
  MMC_SDHCI = m;
  MMC_SDHCI_PLTFM = m;
  BLK_DEV_NVME = m;
  SCSI_UFSHCD = m;
  SCSI_UFSHCD_PLATFORM = m;
  SCSI_UFS_ROCKCHIP = m;
  MTD = m;
  MTD_SPI_NOR = m;

  # PCIe (two M.2 slots).
  PCI = yes;
  PCIE_DW_HOST = yes;
  PHY_ROCKCHIP_USBDP = m;
  PHY_ROCKCHIP_INNO_USB2 = m;

  # USB: DWC3 + onboard GL3523 hub.
  USB_DWC3 = m;
  USB_XHCI_HCD = m;
  USB_XHCI_PLATFORM = m;
  USB_EHCI_HCD = m;
  USB_EHCI_HCD_PLATFORM = m;
  USB_OHCI_HCD = m;
  USB_OHCI_HCD_PLATFORM = m;

  # Display, GPU, video decoder.
  DRM = m;
  DRM_ROCKCHIP = m;
  ROCKCHIP_VOP2 = y;
  ROCKCHIP_DW_HDMI_QP = y;
  PHY_ROCKCHIP_SAMSUNG_HDPTX = m;
  DRM_DISPLAY_CONNECTOR = m;
  DRM_PANFROST = m; # Mali-G52
  BACKLIGHT_PWM = m;
  VIDEO_ROCKCHIP_VDEC = m;
  STAGING_MEDIA = y;

  # Audio: SAI6 → HDMI via simple-audio-card.
  SND_SOC = m;
  SND_SOC_ROCKCHIP_SAI = m;
  SND_SIMPLE_CARD = m;
  SND_SOC_HDMI_CODEC = m;

  # --- What gets plugged in ---

  # 5G/LTE modems: USB (Quectel, Fibocom, Sierra, ...) and PCIe (MHI, T7xx).
  USB_SERIAL = m;
  USB_SERIAL_OPTION = m;
  USB_SERIAL_QUALCOMM = m;
  USB_SERIAL_SIERRAWIRELESS = m;
  USB_SERIAL_CH341 = m;
  USB_SERIAL_CP210X = m;
  USB_SERIAL_FTDI_SIO = m;
  USB_SERIAL_PL2303 = m;
  USB_ACM = m;
  USB_NET_DRIVERS = m;
  USB_USBNET = m;
  USB_NET_QMI_WWAN = m;
  USB_NET_CDC_MBIM = m;
  USB_NET_CDC_NCM = m;
  USB_NET_CDCETHER = m;
  USB_NET_RNDIS_HOST = m;
  USB_NET_HUAWEI_CDC_NCM = m;
  USB_RTL8152 = m;
  USB_NET_AX88179_178A = m;
  USB_NET_AX8817X = m;
  WWAN = m;
  MHI_BUS = m;
  MHI_BUS_PCI_GENERIC = m;
  MHI_WWAN_CTRL = m;
  MHI_WWAN_MBIM = m;
  MHI_NET = m;
  MTK_T7XX = m;
  IOSM = m;

  # Common PCIe/USB Wi-Fi and Bluetooth (the onboard AIC8800 is out of tree).
  MT7921E = m;
  MT7921U = m;
  MT7925E = m;
  MT7925U = m;
  RTW88 = m;
  RTW88_8822CE = m;
  RTW88_8822CU = m;
  RTW89 = m;
  RTW89_8852BE = m;
  ATH11K = m;
  ATH11K_PCI = m;
  ATH12K = m;
  IWLWIFI = m;
  IWLMVM = m;
  BT = m;
  BT_HCIBTUSB = m;
  BT_HCIBTUSB_MTK = y;
  BT_HCIUART = m;

  # Second Ethernet over PCIe/USB.
  R8169 = m;
  IGB = m;
  IGC = m;

  # Storage and input over USB.
  USB_STORAGE = m;
  USB_UAS = m;
  HID_GENERIC = m;
  USB_HID = m;
  SND_USB_AUDIO = m;
  USB_GADGET = m;

  # --- Software NixOS and a router are expected to have ---
  # nixpkgs' common config sets the sub-options of these (NF_TABLES_INET,
  # EXT2_FS_XATTR, PPP_MULTILINK, ...) and relies on autoModules for the
  # parents, so they have to be listed here.

  # Filesystems and code pages (vfat mounts need nls_cp437).
  EXT2_FS = m;
  XFS_FS = m;
  EXFAT_FS = m;
  NTFS3_FS = m;
  EROFS_FS = m;
  ISO9660_FS = m;
  UDF_FS = m;
  CIFS = m;
  NFSD = m;
  NLS_CODEPAGE_437 = m;
  NLS_ASCII = m;

  # Block: RAID (the installer's initrd), LVM, LUKS, verity, NBD.
  MD_RAID0 = m;
  MD_RAID1 = m;
  MD_RAID10 = m;
  MD_RAID456 = m;
  DM_CRYPT = m;
  DM_SNAPSHOT = m;
  DM_THIN_PROVISIONING = m;
  DM_MIRROR = m;
  DM_RAID = m;
  DM_VERITY = m;
  BLK_DEV_NBD = m;
  CRYPTO_USER_API_SKCIPHER = m;
  CRYPTO_USER_API_AEAD = m;
  CRYPTO_USER_API_RNG = m;
  CRYPTO_XTS = m;

  # nftables (NixOS firewall), incl. flow offload for routing.
  NF_TABLES = m;
  NFT_CT = m;
  NFT_NAT = m;
  NFT_MASQ = m;
  NFT_REDIR = m;
  NFT_REJECT = m;
  NFT_LOG = m;
  NFT_LIMIT = m;
  NFT_COMPAT = m;
  NFT_FIB_INET = m;
  NFT_FIB_IPV4 = m;
  NFT_FIB_IPV6 = m;
  NFT_SOCKET = m;
  NFT_TPROXY = m;
  NFT_NUMGEN = m;
  NFT_QUOTA = m;
  NFT_CONNLIMIT = m;
  NFT_HASH = m;
  NF_FLOW_TABLE = m;
  NF_FLOW_TABLE_INET = m;
  NFT_FLOW_OFFLOAD = m;
  IP_SET = m;
  NETFILTER_XT_SET = m;

  # VPNs and tunnels.
  WIREGUARD = m;
  INET_ESP = m;
  INET6_ESP = m;
  XFRM_USER = m;
  NET_KEY = m;
  VXLAN = m;
  NET_IPGRE_DEMUX = m;
  NET_IPGRE = m;
  IPVLAN = m;
  MACVTAP = m;

  # PPP/PPPoE/L2TP (WAN uplinks).
  PPP = m;
  PPPOE = m;
  PPP_ASYNC = m;
  PPP_SYNC_TTY = m;
  PPP_DEFLATE = m;
  PPP_BSDCOMP = m;
  PPP_MPPE = m;
  L2TP = m;

  # Traffic shaping / bufferbloat.
  NET_SCH_FQ_CODEL = m;
  NET_SCH_FQ = m;
  NET_SCH_CAKE = m;
  NET_SCH_HTB = m;
  NET_SCH_TBF = m;
  NET_SCH_INGRESS = m;
  NET_CLS_U32 = m;
  NET_CLS_FLOWER = m;
  NET_ACT_MIRRED = m;
  IFB = m;
  TCP_CONG_BBR = m;

  # Misc.
  INPUT_UINPUT = m;
  BT_RFCOMM = m;
  BT_BNEP = m;
  LEDS_TRIGGER_NETDEV = m;
}
// lib.optionalAttrs (lib.versionAtLeast series "7.0") {
  # RK3576 NPU via the upstream "rocket" accel driver + rk3576-npu-v14.
  DRM_ACCEL = yes;
  DRM_ACCEL_ROCKET = module;
}
