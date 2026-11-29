{ pkgs }:
let
  inherit (pkgs) lib nerd-fonts;
  packages = import ../../../nix/lib/linux-packages.nix { inherit pkgs; };
in
lib.attrsets.attrValues (
  packages "home"
  // {
    # User fonts belong to the same generation as the user environment
    inherit (nerd-fonts) jetbrains-mono;
    inherit (pkgs) noto-fonts-color-emoji;
  }
)
