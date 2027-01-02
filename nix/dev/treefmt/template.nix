{
  lib,
  pkgs,
  pythonWriter,
}:
let
  pythonSource = import ../../lib/python-source.nix { inherit lib; };
in
pythonWriter "/bin/template-format" {
  makeWrapperArgs = [
    "--add-flag"
    (lib.meta.getExe pkgs.prettier)
  ];
} (pythonSource ./template.py)
