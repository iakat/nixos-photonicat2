# nixpkgs overlay. Everything lives under pkgs.photonicat2, so nothing in
# nixpkgs is shadowed.
final: _prev:

let
  inherit (final) lib;

  # Out-of-tree modules for the board, as a linuxPackages extension. Applied to
  # whatever kernel package set is in use (see modules/photonicat2.nix).
  kernelPackagesExtension = kfinal: _: {
    photonicat-pm = kfinal.callPackage ./pkgs/photonicat-pm.nix { };
    aic8800-usb = kfinal.callPackage ./pkgs/aic8800.nix { };
  };

  # A nixpkgs kernel with the board patches + its module set.
  # Plain import, not callPackage: the kernel must keep its own .override,
  # which NixOS uses for boot.kernelPatches.
  mkKernelPackages =
    kernel:
    (final.linuxPackagesFor (import ./pkgs/linux.nix { inherit lib kernel; })).extend
      kernelPackagesExtension;
in
{
  photonicat2 = lib.makeScope final.newScope (self: {
    rk3576-blobs = self.callPackage ./pkgs/rk3576-blobs.nix { };
    uboot = self.callPackage ./pkgs/uboot.nix { };
    usb-hub-watchdog = self.callPackage ./pkgs/usb-hub-watchdog.nix { };
    fm350 = self.callPackage ./pkgs/fm350 { };
    flash-tools = self.callPackage ./pkgs/flash-tools.nix { };
    maskrom-flash = self.callPackage ./pkgs/maskrom-flash.nix { };

    # Latest LTS and latest mainline series this flake carries patches for.
    # The flake check `kernel-latest` fails when nixpkgs' linux_latest moves
    # past linuxPackages_latest, i.e. when a new series needs porting.
    linuxPackages_lts = mkKernelPackages final.linux_6_18;
    linuxPackages_latest = mkKernelPackages final.linux_7_3;

    inherit mkKernelPackages kernelPackagesExtension;
  });
}
