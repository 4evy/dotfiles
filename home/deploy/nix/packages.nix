{ pkgs }:
let
  inherit (pkgs) lib nerd-fonts;
  packages = import ../../../nix/lib/linux-packages.nix { inherit pkgs; };
  inherit (import ../../../data/nix/applications.nix) fedora;
  inherit (packages "home") kitty;
  inherit (pkgs.unstable) mesa;
  # Fedora has no /run/opengl-driver; expose Mesa's GLVND providers to Kitty
  kittyDrivers = pkgs.linkFarm "kitty-gl-drivers" {
    "libGLX_mesa.so.0" = "${mesa}/lib/libGLX_mesa.so.0";
    "libEGL_mesa.so.0" = "${mesa}/lib/libEGL_mesa.so.0";
  };
in
lib.attrsets.attrValues (
  builtins.removeAttrs (packages "home") (lib.lists.optional (!fedora.zed) "zed-editor")
  // {
    # User fonts belong to the same generation as the user environment
    inherit (nerd-fonts) jetbrains-mono;
    inherit (pkgs) noto-fonts-color-emoji;
    kitty = pkgs.symlinkJoin {
      name = "kitty-fedora";
      paths = [
        kitty
        kitty.terminfo
      ];
      nativeBuildInputs = [ pkgs.makeWrapper ];
      postBuild = ''
        wrapProgram "$out/bin/kitty" \
          --prefix LD_LIBRARY_PATH : ${kittyDrivers} \
          --prefix LIBGL_DRIVERS_PATH : ${mesa}/lib/dri \
          --set-default __EGL_VENDOR_LIBRARY_FILENAMES \
            ${mesa}/share/glvnd/egl_vendor.d/50_mesa.json
      '';
      inherit (kitty) meta passthru;
    };
  }
)
