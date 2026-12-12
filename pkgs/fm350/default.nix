# Fibocom FM350-GL over USB: RNDIS + AT-command connection daemon and CLI
# (photonicat2-fm350 run | status | at CMD... | power-cycle).
{
  lib,
  stdenvNoCC,
  python3,
}:

stdenvNoCC.mkDerivation {
  pname = "photonicat2-fm350";
  version = "0.1.0";

  src = ./photonicat2-fm350.py;
  dontUnpack = true;

  # Only the standard library; patchShebangs points it at the host's python3.
  buildInputs = [ python3 ];

  installPhase = ''
    runHook preInstall
    install -Dm755 $src $out/bin/photonicat2-fm350
    runHook postInstall
  '';

  meta = {
    description = "Fibocom FM350-GL USB (RNDIS + AT) connection manager for the Photonicat 2";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
    mainProgram = "photonicat2-fm350";
  };
}
