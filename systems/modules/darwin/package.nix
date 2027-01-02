{
  lib,
  libffi,
  writeText,
  stdenv,
  swift,
  swiftpm,
  fetchSwiftPMDeps,
  prefetch-swiftpm-deps,
  darwinMinVersionHook,
  coreutils,
  gnused,
  writeShellApplication,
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
    hash = "sha256-VegRQ3yFF4KuD+Nkzd+9v5VnO1uiqrXHyevLoxbdtto=";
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
  # Input Monitoring requires the agents' linker signatures to remain intact
  dontStrip = true;

  # Activation and permission discovery must see the same Brewfile imports
  passthru = {
    homebrewSource = import ../../../data/homebrew/source.nix { inherit lib; };
    updateScript = lib.meta.getExe (writeShellApplication {
      name = "update-dotfiles-permissions";
      runtimeInputs = [
        coreutils
        gnused
        prefetch-swiftpm-deps
        swift
        swiftpm
      ];
      text = ''
        cd systems/modules/darwin
        tmp=$(mktemp -d)
        trap 'rm -rf "$tmp"' EXIT
        cp Package.swift Package.resolved "$tmp/"
        swift package --package-path "$tmp" update
        if cmp -s Package.resolved "$tmp/Package.resolved"; then
          exit 0
        fi
        hash=$(prefetch-swiftpm-deps "$tmp/Package.resolved")
        if [[ ! $hash =~ ^sha256-[A-Za-z0-9+/]{43}=$ ]]; then
          echo "Unexpected SwiftPM dependency hash: $hash" >&2
          exit 1
        fi
        sed -i -E "s|^(    hash = \")sha256-[^\"]+(\";)$|\1$hash\2|" package.nix
        cp "$tmp/Package.resolved" Package.resolved
      '';
    });
  };

  postInstall = ''
    mkdir -p "$out/libexec"
    mv "$out/bin/dotfiles-tcc-worker" "$out/libexec/"
    install -Dm644 ${../../../data/macos/permissions.toml} "$out/share/dotfiles/data/macos/permissions.toml"
    cp -R ${finalAttrs.passthru.homebrewSource}/. "$out/share/dotfiles/"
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
