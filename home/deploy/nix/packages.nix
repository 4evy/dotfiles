{ pkgs }:
let
  inherit (pkgs) lib nerd-fonts;
  packages = import ../../../nix/lib/linux-packages.nix { inherit pkgs; };
  inherit (import ../../../data/nix/applications.nix) fedora;
in
lib.attrsets.attrValues (
  builtins.removeAttrs (packages "home") (lib.lists.optional (!fedora.zed) "zed-editor")
  // {
    # User fonts belong to the same generation as the user environment
    inherit (nerd-fonts) jetbrains-mono;
    inherit (pkgs) noto-fonts-color-emoji;
  }
)
