let
  root = toString ../..;
  # Only tracked flake sources belong in the store, not local build trees
  flake = builtins.getFlake "git+file:${root}";
  system = builtins.currentSystem;
  pkgs = import (import ../../.tack).nixpkgs { inherit system; };
  inherit (pkgs) lib writeShellApplication;
in
# Realize only the selected updateScript, not the package it updates
lib.attrsets.mapAttrs (
  _: package:
  writeShellApplication {
    name = "update-package";
    text = ''
      cd ${lib.strings.escapeShellArg root}
      exec ${lib.strings.escapeShellArgs (lib.lists.toList package.updateScript)} "$@"
    '';
  }
) flake.packages.${system}
