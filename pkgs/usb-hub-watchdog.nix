# Armbian's Photonicat 2 USB hub watchdog: after a warm reboot the onboard
# GL3523 hubs sometimes come back with only one of their USB2/USB3 halves.
# This rebinds the onboard-usb-dev platform device until both are present.
{
  writeShellApplication,
  coreutils,
}:

writeShellApplication {
  name = "photonicat2-usb-hub-watchdog";
  runtimeInputs = [ coreutils ];
  # Upstream script verbatim (its own shebang line becomes a comment).
  text = builtins.readFile ./photonicat2-usb-hub-watchdog.sh;
}
