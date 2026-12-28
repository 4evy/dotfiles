{ lib }:
lib.fileset.toSource {
  root = ../..;
  fileset = lib.fileset.unions [
    ../../Brewfile
    ./bundle.json
    ./tools.json
  ];
}
