{
  lib,
  pkgs,
  ...
}:
let
  helper = pkgs.stdenv.mkDerivation {
    name = "arctis-volume-keys";
    dontUnpack = true;
    nativeBuildInputs = [ pkgs.swift ];
    buildInputs = [ pkgs.hidapi ];
    # Input Monitoring requires the linker's signature to remain intact
    dontStrip = true;
    buildPhase = ''
      swiftc -O -target ${pkgs.stdenv.hostPlatform.swift.triple} \
        -import-objc-header ${pkgs.hidapi}/include/hidapi/hidapi_darwin.h \
        -L${pkgs.hidapi}/lib -lhidapi -Xlinker -adhoc_codesign \
        ${./volume.swift} -o arctis-volume-keys
    '';
    installPhase = ''
      install -Dm755 arctis-volume-keys "$out/bin/arctis-volume-keys"
    '';
  };
  executable = lib.meta.getExe' helper "arctis-volume-keys";
in
{
  launchd.agents.arctis-volume-keys.config = {
    Label = "dev.4evy.arctis-volume-keys";
    ProgramArguments = [ executable ];
    RunAtLoad = true;
    KeepAlive = {
      SuccessfulExit = false;
    };
  };
}
