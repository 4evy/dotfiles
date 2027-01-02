{
  buildPackages,
  lib,
  curl,
  gh,
  nix,
  python315,
  python315Packages,
  writers,
  writeShellApplication,
}:
let
  pythonSource = import ../python-source.nix { inherit lib; };
  updateBinaryPins =
    writers.makePythonWriter python315 python315Packages buildPackages.python315Packages
      "/bin/update-binary-pins"
      {
        # The repository formats Python separately from the writer's 79-column check
        flakeIgnore = [ "E501" ];
      }
      (pythonSource ./pins.py);
in
/**
  Package the updater for a binary pin owned by this repository

  # Inputs
  `name`: binary pin name accepted by `pins.py`

  # Type
  `binaryPinPackage :: String -> Derivation`

  # Examples
  `(binaryPinPackage "bun").meta.mainProgram` returns `"update-bun"`
*/
name:
let
  application = writeShellApplication {
    name = "update-${name}";
    passthru.updateScript = lib.meta.getExe application;
    runtimeInputs =
      if
        lib.lists.elem name [
          "rex"
          "super-engineering"
        ]
      then
        [
          curl
          nix
        ]
      else
        [ gh ];
    text = ''exec ${lib.meta.getExe updateBinaryPins} ${lib.strings.escapeShellArg name} "$@"'';
  };
in
application
