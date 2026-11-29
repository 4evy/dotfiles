{
  lib,
  stdenvNoCC,
  fetchurl,
  buildFHSEnv,
  _7zz,
  autoPatchelfHook,
  makeBinaryWrapper,
  makeShellWrapper,
  stdenv,
  libxcb,
  libglvnd,
  libxkbcommon,
  openssl,
  fontconfig,
  freetype,
  vulkan-loader,
  mesa,
  nix-gl-host,
  wayland,
  xdg-utils,
  zenity,
  writeShellApplication,
  coreutils,
  curl,
  jq,
  nix,
  useFHSEnv ? true,
}:

let
  inherit (import ../../lib/nix/update-script.nix { inherit lib; })
    prefetchHash
    replaceFileFromCommand
    ;
  pins = lib.trivial.importJSON ./sources.json;
  artifactRevisionPrefixLength = 8;

  sources = {
    aarch64-darwin = {
      arch = "arm64";
    };
    x86_64-linux = {
      arch = "x86_64";
    };
    aarch64-linux = {
      arch = "aarch64";
    };
  };
  source = sources.${stdenvNoCC.hostPlatform.system};
  sourceHash = pins.hashes.${stdenvNoCC.hostPlatform.system};
  linuxSystems = lib.lists.filter (lib.strings.hasSuffix "-linux") (lib.attrsets.attrNames sources);
  meta = {
    description = "Workspace for coding agents, terminals, and Git worktrees";
    homepage = "https://super.engineering";
    license = lib.licenses.unfree;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    maintainers = [ lib.maintainers._4evy ];
    mainProgram = "super-engineering";
  };

  # Isolate strict manifest generation from the FHS launcher's shell options
  nvidiaIcd = writeShellApplication {
    name = "super-engineering-nvidia-icd";
    meta.mainProgram = "super-engineering-nvidia-icd";
    runtimeInputs = [
      coreutils
      jq
    ];
    text = ''
      for icd in /etc/vulkan/icd.d/nvidia*.json \
        /usr/local/share/vulkan/icd.d/nvidia*.json /usr/share/vulkan/icd.d/nvidia*.json; do
        [ -r "$icd" ] || continue

        driver_cache="''${XDG_CACHE_HOME:-$HOME/.cache}/super-engineering"
        mkdir -p "$driver_cache"
        icd_tmp=$(mktemp "$driver_cache/nvidia-icd.XXXXXX")
        trap 'rm -f "$icd_tmp"' EXIT

        # Keep the host API version and resolve the library through nix-gl-host
        jq '.ICD.library_path |= split("/")[-1]' "$icd" > "$icd_tmp"
        mv -f "$icd_tmp" "$driver_cache/nvidia-icd.json"
        printf '%s\n' "$driver_cache/nvidia-icd.json"
        exit 0
      done
    '';
  };

  # Vulkan accepts ICD directories, but host NVIDIA paths need rewriting
  # NixOS keeps its system drivers from /run/opengl-driver
  graphicsEnvironment = ''
    if [ ! -e /etc/NIXOS ]; then
      driver_files="''${VK_ADD_DRIVER_FILES:+$VK_ADD_DRIVER_FILES:}${mesa}/share/vulkan/icd.d"
      if [ -d /sys/module/nvidia ]; then
        host_driver_path=$(${lib.meta.getExe nix-gl-host} --print-ld-library-path) || exit "$?"
        export LD_LIBRARY_PATH="$host_driver_path''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
        nvidia_icd=$(${lib.meta.getExe nvidiaIcd}) || exit "$?"
        driver_files="$driver_files''${nvidia_icd:+:$nvidia_icd}"
      fi
      if [ -z "''${VK_DRIVER_FILES:-}" ] && [ -z "''${VK_ICD_FILENAMES:-}" ]; then
        export VK_DRIVER_FILES="$driver_files"
      fi
    fi
  '';

  /**
    Expose a Linux release's original binaries and share tree without fixups.

    # Inputs

    `finalAttrs`: Linux release attributes with `pname`, `version`, `src`, and
    `meta`.

    # Type

    `unwrapped :: AttrSet -> Derivation`

    # Examples

    ```nix
    (unwrapped (lib.fixedPoints.fix commonAttrs)).pname
    => "super-engineering-unwrapped"
    ```
  */
  unwrapped =
    finalAttrs:
    stdenvNoCC.mkDerivation {
      pname = "${finalAttrs.pname}-unwrapped";
      inherit (finalAttrs) version src meta;
      passthru = { inherit updateScript; };

      dontConfigure = true;
      dontBuild = true;
      # Keep the bundled CLI helpers for both architectures unchanged
      dontFixup = true;

      installPhase = ''
        runHook preInstall

        mkdir -p "$out"
        cp -r bin share BUILD-MANIFEST.txt "$out/"

        runHook postInstall
      '';
    };

  /**
    Package the Linux release with native runtime wrappers instead of an
    FHS environment.

    # Inputs

    `finalAttrs`: Linux release attributes with the `unwrapped` package,
    revision, and updater in `passthru`.

    # Type

    `mkNative :: AttrSet -> Derivation`

    # Examples

    ```nix
    (mkNative (lib.fixedPoints.fix commonAttrs)).pname
    => "super-engineering-native"
    ```
  */
  mkNative =
    finalAttrs:
    finalAttrs.passthru.unwrapped.overrideAttrs {
      pname = "${finalAttrs.pname}-native";
      dontFixup = false;
      dontStrip = true;
      dontPatchELF = true;
      dontAutoPatchelf = true;
      dontPatchShebangs = true;
      nativeBuildInputs = [
        autoPatchelfHook
        makeBinaryWrapper
        makeShellWrapper
      ];
      buildInputs = [
        (lib.attrsets.getLib stdenv.cc.cc)
        libxcb
        libxkbcommon
        openssl
      ];
      installPhase = ''
        runHook preInstall

        mkdir -p "$out/lib/super-engineering" "$out/bin"
        cp -r bin BUILD-MANIFEST.txt "$out/lib/super-engineering/"
        cp -r share "$out/"

        runHook postInstall
      '';
      postFixup = ''
        # Remote helpers must remain usable outside the Nix store
        autoPatchelf "$out/lib/super-engineering/bin/super-engineering" \
          "$out/lib/super-engineering/bin/sc"
        makeShellWrapper "$out/lib/super-engineering/bin/super-engineering" \
          "$out/bin/super-engineering" \
          --prefix LD_LIBRARY_PATH : "${
            lib.strings.makeLibraryPath [
              fontconfig
              freetype
              # NVIDIA's Vulkan ICD dlopens EGL and XCB extension libraries
              libglvnd
              libxcb
              vulkan-loader
              wayland
            ]
          }" \
          --prefix PATH : "${
            lib.strings.makeBinPath [
              xdg-utils
              zenity
            ]
          }" \
          --run ${lib.strings.escapeShellArg graphicsEnvironment}
        makeBinaryWrapper "$out/lib/super-engineering/bin/sc" "$out/bin/sc"
      '';
      passthru = {
        inherit (finalAttrs.passthru) rev unwrapped updateScript;
      };
    };

  /**
    Run the Linux release's standalone `sc` binary in an FHS environment.

    # Inputs

    `finalAttrs`: Linux release attributes with `pname`, `version`, `meta`, and
    the `unwrapped` package in `passthru`.

    # Type

    `cli :: AttrSet -> Derivation`

    # Examples

    ```nix
    (cli (lib.fixedPoints.fix commonAttrs)).meta.mainProgram
    => "sc"
    ```
  */
  cli =
    finalAttrs:
    buildFHSEnv {
      pname = "${finalAttrs.pname}-cli";
      inherit (finalAttrs) version;
      executableName = "sc";
      runScript = lib.meta.getExe' finalAttrs.passthru.unwrapped "sc";
      passthru = { inherit updateScript; };
      meta = finalAttrs.meta // {
        mainProgram = "sc";
      };
    };

  # Run from the repository root to refresh every platform, including same-day builds
  updateScript = lib.meta.getExe (writeShellApplication {
    name = "update-super-engineering";
    meta.mainProgram = "update-super-engineering";
    runtimeInputs = [
      coreutils
      curl
      jq
      nix
    ];
    text = ''
      file=packages/super-engineering/sources.json
      payload=$(curl -fsSL https://releases.super.engineering/linux/nightly/manifest.json \
        | jq -er '.payload | @base64d | fromjson')
      darwin_payload=$(curl -fsSL https://releases.super.engineering/latest-v2.json \
        | jq -ec '.nightly')
      rev=$(jq -er '.artifacts["x86_64-unknown-linux-gnu"].commit' <<< "$payload")
      version="0-unstable-$(jq -er '.date' <<< "$payload")"
      darwin_rev=$(jq -er '.artifacts["aarch64-apple-darwin"].sha' <<< "$darwin_payload")
      darwin_version="0-unstable-$(jq -er '.date' <<< "$darwin_payload")"
      hashes='{}'

      ${lib.strings.concatMapAttrsStringSep "\n" (
        system: source:
        let
          isDarwin = lib.strings.hasSuffix "-darwin" system;
          target = if isDarwin then "aarch64-apple-darwin" else "${source.arch}-unknown-linux-gnu";
        in
        ''
          url=$(jq -er --arg target ${lib.strings.escapeShellArg target} '.artifacts[$target].url' \
            <<< "${if isDarwin then "$darwin_payload" else "$payload"}")
          hash=$(${prefetchHash { url = ''"$url"''; }})
          hashes=$(jq --arg system ${lib.strings.escapeShellArg system} --arg hash "$hash" \
            '. + {($system): $hash}' <<< "$hashes")
        ''
      ) sources}

      ${replaceFileFromCommand {
        target = ''"$file"'';
        command = ''
          jq -n \
            --arg version "$version" --arg rev "$rev" \
            --arg darwin_version "$darwin_version" --arg darwin_rev "$darwin_rev" \
            --argjson hashes "$hashes" \
            '{
              linux: {version: $version, rev: $rev},
              darwin: {version: $darwin_version, rev: $darwin_rev},
              hashes: $hashes
            }'
        '';
      }}
    '';
  });

  /**
    Define the Linux release attributes shared by the FHS and native packages.

    # Inputs

    `finalAttrs`: Final Linux release attributes, including overrides for the
    revision and the package variants.

    # Type

    `commonAttrs :: AttrSet -> AttrSet`

    # Examples

    ```nix
    (lib.fixedPoints.fix commonAttrs).meta.platforms
    => [ "aarch64-linux" "x86_64-linux" ]
    ```
  */
  commonAttrs = finalAttrs: {
    pname = "super-engineering";
    inherit (pins.linux) version;

    src = fetchurl {
      url = "https://releases.super.engineering/linux/nightly/${finalAttrs.passthru.rev}/super-engineering-nightly-${
        lib.strings.substring 0 artifactRevisionPrefixLength finalAttrs.passthru.rev
      }-linux-${source.arch}.tar.gz";
      hash = sourceHash;
    };

    passthru = {
      inherit (pins.linux) rev;

      # Share the fixed point so overrideAttrs updates every variant
      unwrapped = unwrapped finalAttrs;
      native = mkNative finalAttrs;
      cli = cli finalAttrs;
      inherit updateScript;
    };

    meta = meta // {
      platforms = linuxSystems;
    };
  };

  # Keep native evaluation independent of the FHS builder
  native = mkNative (lib.fixedPoints.fix commonAttrs);

  fhs = buildFHSEnv (
    finalAttrs:
    commonAttrs finalAttrs
    // {
      /**
        Select the runtime packages installed into the FHS environment.

        # Inputs

        `pkgs`: Package set for the target system.

        # Type

        `targetPkgs :: AttrSet -> [Derivation]`

        # Examples

        ```nix
        lib.lists.length (targetPkgs pkgs)
        => 11
        ```
      */
      targetPkgs =
        pkgs:
        lib.attrsets.attrVals [
          "fontconfig"
          "freetype"
          "libglvnd"
          "libxcb"
          "libxkbcommon"
          "openssl"
          "vulkan-loader"
          "wayland"
          "xdg-utils"
          "zenity"
          "zsh"
        ] pkgs;

      extraPreBwrapCmds = graphicsEnvironment;

      runScript = lib.meta.getExe finalAttrs.passthru.unwrapped;

      extraInstallCommands = ''
        ln -s "${finalAttrs.passthru.unwrapped}/share" "$out/share"
        ln -s "${lib.meta.getExe finalAttrs.passthru.cli}" "$out/bin/sc"
      '';
    }
  );

  darwin = stdenvNoCC.mkDerivation (finalAttrs: {
    pname = "super-engineering";
    inherit (pins.darwin) version;

    src = fetchurl {
      url = "https://releases.super.engineering/nightly/super.engineering-nightly-${
        lib.strings.substring 0 artifactRevisionPrefixLength finalAttrs.passthru.rev
      }-${source.arch}.dmg";
      hash = sourceHash;
    };

    nativeBuildInputs = [
      _7zz
      makeBinaryWrapper
    ];
    unpackPhase = ''
      runHook preUnpack

      # APFS alternate streams become extra files and invalidate the signature
      7zz x -y -sns- "$src"

      runHook postUnpack
    '';
    dontConfigure = true;
    dontBuild = true;
    # Preserve the signed bundle and every bundled remote CLI helper
    dontFixup = true;
    installPhase = ''
      runHook preInstall

      mkdir -p "$out/Applications" "$out/bin"
      cp -R super.engineering.app "$out/Applications/"
      makeWrapper "$out/Applications/super.engineering.app/Contents/MacOS/super.engineering" \
        "$out/bin/super-engineering"
      makeWrapper "$out/Applications/super.engineering.app/Contents/MacOS/se" "$out/bin/se"

      runHook postInstall
    '';

    passthru = {
      inherit (pins.darwin) rev;
      inherit updateScript;
    };
    meta = meta // {
      platforms = [ "aarch64-darwin" ];
    };
  });
in
if stdenvNoCC.hostPlatform.isDarwin then
  darwin
else if useFHSEnv then
  fhs
else
  native
