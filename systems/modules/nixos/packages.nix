{
  inputs,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib.attrsets) attrValues;
  inherit (lib.strings) makeSearchPathOutput;
  inherit (pkgs) eupkgs stdenv unstable;
  inherit (unstable)
    llvmPackages
    luaPackages
    nh
    openssh_hpn
    openssl
    rustPlatform
    zlib
    ;
  inherit (llvmPackages) libclang;
  packages = import ../../../nix/lib/linux-packages.nix { inherit pkgs; };
  rustPkgConfigPath = makeSearchPathOutput "dev" "lib/pkgconfig" (attrValues {
    inherit openssl zlib;
  });
in
{
  _class = "nixos";

  config = {
    programs = {
      ai.enable = true;

      nh = {
        enable = true;
        package = nh;
      };

      # Select the HPN implementation for both the client and the server;
      # installing it as an extra package leaves the NixOS modules on OpenSSH.
      ssh.package = openssh_hpn;
    };

    environment.systemPackages = attrValues (
      packages "nixos"
      // {
        hjem = inputs.hjem.packages.${stdenv.hostPlatform.system}.hjem;
        inherit (inputs.self.packages.${stdenv.hostPlatform.system}) ghidra-suite;
        inherit (pkgs)
          mitos
          jj-patched
          theme-run
          dotfiles-workstation
          dotool
          ;
        inherit (luaPackages) luacheck;
        inherit (eupkgs) yt-dlp-script;
      }
    );

    environment.sessionVariables = {
      LIBCLANG_PATH = "${libclang.lib}/lib";
      PKG_CONFIG_PATH = rustPkgConfigPath;
      RUST_SRC_PATH = "${rustPlatform.rustLibSrc}";
    };
  };
}
