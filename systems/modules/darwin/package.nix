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
  writeShellApplication,
}:
let
  root = ./swift;
  /**
    Build and update one Darwin SwiftPM package

    `name` names both the derivation and its main executable, `directory` selects
    its package under `swift/`, and `localPackages` defaults to no siblings

    # Type
    `swiftPackage :: AttrSet -> Derivation`

    # Example
    `(swiftPackage { name = "dotfiles-keyboard"; directory = "keyboard"; description = "Window shortcuts"; }).name`
    returns `"dotfiles-keyboard"`
  */
  swiftPackage =
    {
      name,
      directory,
      description,
      localPackages ? [ ],
    }:
    let
      packageDir = root + "/${directory}";
      lockfile = packageDir + "/Package.resolved";
    in
    stdenv.mkDerivation {
      inherit name;
      src = lib.fileset.toSource {
        inherit root;
        fileset = lib.fileset.unions (
          [
            (packageDir + "/Package.swift")
            (packageDir + "/Sources")
            lockfile
          ]
          ++ lib.lists.concatMap (local: [
            (root + "/${local}/Package.swift")
            (root + "/${local}/Sources")
          ]) localPackages
        );
      };
      sourceRoot = "source/${directory}";
      swiftpmDeps = fetchSwiftPMDeps {
        inherit name;
        # Source edits shouldn't invalidate the vendor derivation
        src = lib.fileset.toSource {
          root = packageDir;
          fileset = lockfile;
        };
        hash = lib.strings.removeSuffix "\n" (builtins.readFile (packageDir + "/Package.resolved.sha256"));
      };
      nativeBuildInputs = [
        swift
        swiftpm
      ];
      buildInputs = [ (darwinMinVersionHook "15.0") ];
      strictDeps = true;
      # Input Monitoring requires the executables' linker signatures to remain intact
      dontStrip = true;

      passthru.updateScript = lib.meta.getExe (writeShellApplication {
        name = "update-${name}";
        runtimeInputs = [
          coreutils
          prefetch-swiftpm-deps
          swift
          swiftpm
        ];
        text = ''
          cd systems/modules/darwin/swift
          tmp=$(mktemp -d)
          trap 'rm -rf "$tmp"' EXIT
          for package in ${lib.strings.escapeShellArgs ([ directory ] ++ localPackages)}; do
            mkdir -p "$tmp/$package"
            cp "$package/Package.swift" "$tmp/$package/"
          done
          cp ${directory}/Package.resolved "$tmp/${directory}/"
          swift package --package-path "$tmp/${directory}" update
          if cmp -s ${directory}/Package.resolved "$tmp/${directory}/Package.resolved"; then
            exit 0
          fi
          hash=$(prefetch-swiftpm-deps "$tmp/${directory}/Package.resolved")
          if [[ ! $hash =~ ^sha256-[A-Za-z0-9+/]{43}=$ ]]; then
            echo "Unexpected SwiftPM dependency hash: $hash" >&2
            exit 1
          fi
          cp "$tmp/${directory}/Package.resolved" ${directory}/Package.resolved
          printf '%s\n' "$hash" > ${directory}/Package.resolved.sha256
        '';
      });

      meta = {
        inherit description;
        license = lib.licenses.mit;
        mainProgram = name;
        platforms = [ "aarch64-darwin" ];
      };
    };
  homebrewSource = import ../../../data/homebrew/source.nix { inherit lib; };
in
{
  arctis-volume-keys = swiftPackage {
    name = "arctis-volume-keys";
    directory = "arctis";
    description = "Arctis headset volume synchronization";
    localPackages = [ "hid" ];
  };

  dotfiles-keyboard = swiftPackage {
    name = "dotfiles-keyboard";
    directory = "keyboard";
    description = "macOS window and media shortcuts";
  };

  dotfiles-permissions =
    (swiftPackage {
      name = "dotfiles-permissions";
      directory = "permissions";
      description = "macOS permissions reconciliation and signed helpers";
      localPackages = [ "hid" ];
    }).overrideAttrs
      (old: {
        buildInputs = old.buildInputs ++ [ libffi ];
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
        # Activation and permission discovery must see the same Brewfile imports
        passthru = old.passthru // {
          inherit homebrewSource;
        };

        postInstall = ''
          mkdir -p "$out/libexec"
          mv "$out/bin/dotfiles-tcc-worker" "$out/libexec/"
          install -Dm644 ${../../../data/macos/permissions.toml} "$out/share/dotfiles/data/macos/permissions.toml"
          cp -R ${homebrewSource}/. "$out/share/dotfiles/"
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
      });
}
