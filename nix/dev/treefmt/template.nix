{ lib, pkgs }:
let
  pythonSource = import ../../lib/python-source.nix { inherit lib; };
in
pkgs.writers.writePython3Bin "template-format" {
  makeWrapperArgs = [
    "--add-flag"
    (lib.meta.getExe pkgs.prettier)
  ];
} (pythonSource ./template.py)
