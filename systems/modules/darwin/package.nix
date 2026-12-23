{
  lib,
  libffi,
  writeText,
  stdenv,
  swift,
  swiftpm,
  fetchSwiftPMDeps,
  darwinMinVersionHook,
}:
stdenv.mkDerivation (finalAttrs: {
  name = "dotfiles-darwin";
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./Package.swift
      ./Package.resolved
      ./Sources
    ];
  };
  swiftpmDeps = fetchSwiftPMDeps {
    inherit (finalAttrs) name src;
    hash = "sha256-xWn+T2WcVNswyNS7BeBQePrCerQDz+DzsDRrls6UJdw=";
  };
  nativeBuildInputs = [
    swift
    swiftpm
  ];
  buildInputs = [
    libffi
    (darwinMinVersionHook "15.0")
  ];
  # Nixpkgs splits libffi out of the SDK, including its Swift module map
  swiftpmFlags = [
    "-Xcc"
    "-fmodule-map-file=${writeText "ffi.modulemap" ''
      module FFI [system] {
        header "${lib.getDev libffi}/include/ffi.h"
        link "ffi"
        export *
      }
    ''}"
  ];
  strictDeps = true;
  # Input Monitoring requires the Arctis linker's signature to remain intact
  dontStrip = true;

  postInstall = ''
    mkdir -p "$out/libexec"
    mv "$out/bin/dotfiles-tcc-worker" "$out/libexec/"
    install -Dm644 ${../../../Brewfile} "$out/share/dotfiles/Brewfile"
    install -Dm644 ${../../../data/macos/permissions.toml} "$out/share/dotfiles/data/macos/permissions.toml"
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    "$out/bin/dotfiles-permissions" --help >/dev/null
    "$out/bin/dotfiles-permissions" --validate-policy
    "$out/bin/dotfiles-notifications" --help >/dev/null
    "$out/bin/dotfiles-logitech" --help >/dev/null
    runHook postInstallCheck
  '';

  meta = {
    description = "Native macOS permissions, notification and HID tools";
    license = lib.licenses.mit;
    mainProgram = "dotfiles-permissions";
    platforms = [ "aarch64-darwin" ];
  };
})
