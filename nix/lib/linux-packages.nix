{ pkgs }:
let
  inherit (pkgs) lib unstable;
  packageSets = { inherit pkgs unstable; };
  catalog = lib.trivial.importJSON ../../data/nix/linux-packages.json;
in
/**
  Select the package set for each name assigned to the requested profile

  # Type
  `String -> AttrSet`

  # Examples
  The `"home"` profile resolves `ripgrep` from `pkgs`
*/
profile:
lib.attrsets.mapAttrs (name: selection: packageSets.${selection.${profile}}.${name}) (
  lib.attrsets.filterAttrs (_: selection: selection ? ${profile}) catalog
)
