{
  lib,
  pkgs,
  ...
}:
let
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.fileFilter (file: file.hasExt "ts") ./.;
  };
  # Give Input Monitoring to this helper, not to the general Bun interpreter
  helper = pkgs.runCommand "arctis-volume-keys" { } ''
    mkdir -p "$out/bin"
    # Bun clones its own Mach-O before embedding the script on Darwin
    install -m755 ${lib.meta.getExe pkgs.bun} ./bun
    ./bun build --compile --target=bun --no-compile-autoload-bunfig \
      --no-compile-autoload-dotenv ${src}/volume.ts \
      --outfile "$out/bin/arctis-volume-keys"
  '';
  executable = lib.meta.getExe' helper "arctis-volume-keys";
in
{
  launchd.user.agents.arctis-volume-keys.config = {
    Label = "dev.4evy.arctis-volume-keys";
    ProgramArguments = [ executable ];
    EnvironmentVariables.ARCTIS_HIDAPI = "${lib.getLib pkgs.hidapi}/lib/libhidapi.dylib";
    RunAtLoad = true;
    KeepAlive = {
      SuccessfulExit = false;
    };
  };
}
