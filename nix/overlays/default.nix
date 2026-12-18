{ inputs }:
let
  inherit (inputs.nixpkgs) lib;

  dependencies = import ./dependencies.nix { inherit inputs lib; };
  localPackages = import ./packages.nix { inherit inputs lib; };
  upstreamOverrides = import ./upstream.nix { inherit lib; };

  packages = lib.fixedPoints.composeManyExtensions [
    dependencies
    localPackages
    (import ./applications.nix { inherit inputs lib; })
    upstreamOverrides
  ];
in
{
  inherit dependencies packages;
  default = packages;
}
