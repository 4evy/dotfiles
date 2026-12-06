{ pkgs }:
let
  inherit (pkgs) lib unstable;
  packages = import ../lib/linux-packages.nix { inherit pkgs; };
in
{
  go.packages = packages "go";
  jvm.packages = packages "jvm";
  native.packages = packages "native";
  rust = {
    packages = packages "rust";
    nativeBuildInputs = [ unstable.rustPlatform.bindgenHook ];
    env = {
      LIBCLANG_PATH = "${unstable.llvmPackages.libclang.lib}/lib";
      PKG_CONFIG_PATH = lib.strings.makeSearchPathOutput "dev" "lib/pkgconfig" [
        unstable.openssl
        unstable.zlib
      ];
      RUST_SRC_PATH = "${unstable.rustPlatform.rustLibSrc}";
    };
  };
}
