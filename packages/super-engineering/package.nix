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
  jq,
  callPackage,
  useFHSEnv ? true,
}:

let
  inherit (stdenvNoCC.hostPlatform) isDarwin parsed system;
  binaryPinPackage = callPackage ../../nix/lib/update/script.nix { };
  inherit (binaryPinPackage "super-engineering") updateScript;
  pins = lib.trivial.importJSON ./sources.json;
  artifactRevisionPrefixLength = 8;
  sourceHash = pins.hashes.${system};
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
  commonAttrs =
    finalAttrs:
    let
      inherit (finalAttrs) pname version;
      inherit (finalAttrs.passthru) rev unwrapped;

      native = unwrapped.overrideAttrs {
        pname = "${pname}-native";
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
          inherit rev unwrapped;
          inherit (finalAttrs.passthru) updateScript;
        };
      };
    in
    {
      pname = "super-engineering";
      inherit (pins.linux) version;

      src = fetchurl {
        url = "https://releases.super.engineering/linux/nightly/${rev}/super-engineering-nightly-${
          lib.strings.substring 0 artifactRevisionPrefixLength rev
        }-linux-${parsed.cpu.name}.tar.gz";
        hash = sourceHash;
      };

      meta = meta // {
        platforms = lib.lists.filter (lib.strings.hasSuffix "-linux") (lib.attrsets.attrNames pins.hashes);
      };

      # Share the fixed point so overrideAttrs updates every variant
      passthru = {
        inherit (pins.linux) rev;
        inherit native updateScript;
        unwrapped = stdenvNoCC.mkDerivation {
          pname = "${pname}-unwrapped";
          inherit version;
          inherit (finalAttrs) src meta;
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

        cli = buildFHSEnv {
          pname = "${pname}-cli";
          inherit version;
          executableName = "sc";
          runScript = lib.meta.getExe' unwrapped "sc";
          passthru = { inherit updateScript; };
          meta = finalAttrs.meta // {
            mainProgram = "sc";
          };
        };
      };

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
      targetPkgs = lib.attrsets.attrVals [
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
      ];

      extraPreBwrapCmds = graphicsEnvironment;
      runScript = lib.meta.getExe unwrapped;
      extraInstallCommands = ''
        ln -s "${unwrapped}/share" "$out/share"
        ln -s "${lib.meta.getExe finalAttrs.passthru.cli}" "$out/bin/sc"
      '';
    };

  darwin = stdenvNoCC.mkDerivation (finalAttrs: {
    pname = "super-engineering";
    inherit (pins.darwin) version;

    src = fetchurl {
      url = "https://releases.super.engineering/nightly/super.engineering-nightly-${
        lib.strings.substring 0 artifactRevisionPrefixLength finalAttrs.passthru.rev
      }-arm64.dmg";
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
if isDarwin then
  darwin
else if useFHSEnv then
  buildFHSEnv commonAttrs
else
  # Keep native evaluation independent of the FHS builder
  (lib.fixedPoints.fix commonAttrs).passthru.native
