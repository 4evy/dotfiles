{
  lib,
  stdenvNoCC,
  buildPackages,
  unzip,
  patchelf,
  libc,
  linux-pam,
  undmg,
  fetchurl,
  symlinkJoin,
  installShellFiles,
  callPackage,
}:
let
  inherit (stdenvNoCC) buildPlatform hostPlatform;
  inherit (hostPlatform) isDarwin isLinux system;
  canExecute = buildPlatform.canExecute hostPlatform;
  binaryPinPackage = callPackage ../../nix/lib/update/script.nix { };
  pins = lib.trivial.importJSON ./sources.json;
  serverVersion = pins.server.version;
  appVersion = pins.app.version;
  appBuild = pins.app.build;
  appBundle = "Rex.app";
  inherit (hostPlatform.go) GOOS GOARCH;
  serverArtifact = "rex-${GOOS}-${GOARCH}.${if isDarwin then "zip" else "tar.gz"}";
  # Snapshot recipes adapted from Nixpkgs PR #597185
  server = stdenvNoCC.mkDerivation {
    pname = "rex-server";
    version = serverVersion;
    outputs = [
      "out"
      "terminfo"
      "sshConfig"
    ];

    src = fetchurl {
      url = "https://blob.superlogical.com/download/rex/snapshot/${pins.server.rev}/${serverArtifact}";
      hash = pins.hashes.${system};
    };

    __structuredAttrs = true;
    strictDeps = true;
    nativeBuildInputs = lib.lists.optional isDarwin unzip ++ lib.lists.optional isLinux patchelf;
    # Keep stdenv's generated attributes out of the flat archive's source root
    sourceRoot = ".";
    preUnpack = ''
      mkdir source
      cd source
    '';

    dontConfigure = true;
    dontBuild = true;
    # Stripping would invalidate the vendor signature on macOS
    dontStrip = true;
    # Shrinking the Linux RUNPATH would drop PAM, which Rex opens via dlopen
    dontPatchELF = true;

    installPhase = ''
      runHook preInstall

      install -Dm755 rex "$out/bin/rex"
      ln -s rex "$out/bin/rex-open"
      mkdir -p "$out/share"
      ln -s "$terminfo/share/terminfo" "$out/share/terminfo"

      runHook postInstall
    '';

    postInstall = lib.strings.optionalString isLinux ''
      bin="$out/bin/rex"
      libcLib="${lib.attrsets.getLib libc}/lib"
      interpreter=$(patchelf --print-interpreter "$bin")
      # Set RUNPATH first to avoid corrupting the executable (NixOS/nixpkgs#674)
      patchelf --set-rpath "${
        lib.strings.makeLibraryPath [
          libc
          linux-pam
        ]
      }" "$bin"
      patchelf --set-interpreter "$libcLib/''${interpreter##*/}" "$bin"
    '';

    postFixup = import ./terminfo.nix {
      inherit lib isDarwin canExecute;
      tic = lib.meta.getExe' buildPackages.ncurses "tic";
      bundle = fetchurl {
        url = "https://pkgs.superlogical.com/rex/nix/snapshot/${serverVersion}.tar.gz";
        hash = pins.server.supportHash;
      };
    };
  };
  terminal = stdenvNoCC.mkDerivation {
    pname = "rex-terminal";
    version = "${appVersion}.${appBuild}";
    src = fetchurl {
      url = "https://blob.superlogical.com/public/rex-app/snapshot-arm64/Rex-${appVersion}-${appBuild}.dmg";
      hash = pins.app.hash;
    };

    __structuredAttrs = true;
    strictDeps = true;
    nativeBuildInputs = [ undmg ];
    sourceRoot = appBundle;

    dontConfigure = true;
    dontBuild = true;
    # Keep the application and its embedded server signed as shipped
    dontFixup = true;

    installPhase = ''
      runHook preInstall

      app="$out/Applications/${appBundle}"
      mkdir -p "$app" "$out/bin" "$out/share"
      cp -R . "$app"
      ln -s "${server.terminfo}/share/terminfo" "$out/share/terminfo"

      cat > "$out/bin/rex-terminal" <<EOF
      #!${stdenvNoCC.shell}
      exec /usr/bin/open -a "$app" --args "\$@"
      EOF
      chmod +x "$out/bin/rex-terminal"

      runHook postInstall
    '';
  };
in
symlinkJoin {
  pname = "rex";
  version = if isDarwin then "${appVersion}-${appBuild}" else serverVersion;

  paths = [
    server.out
    server.sshConfig
  ];
  nativeBuildInputs = [ installShellFiles ];
  postBuild = ''
    ${lib.strings.optionalString isDarwin ''
      # Link the signed bundle as a unit rather than merging its contents
      ln -s "${terminal}/Applications" "$out/Applications"
      ln -s "${terminal}/bin/rex-terminal" "$out/bin/rex-terminal"
      ln -s rex-terminal "$out/bin/rex-app"
    ''}
    ${lib.strings.optionalString canExecute ''
      for shell in bash fish zsh; do
        "$out/bin/rex" completion "$shell" > "$TMPDIR/rex.$shell"
      done
      installShellCompletion --cmd rex "$TMPDIR"/rex.{bash,fish,zsh}

      # Generate the upstream stub, not a copy of the version-specific guide
      HOME="$TMPDIR/rex-agent-home" "$out/bin/rex" skill setup \
        --agent codex --session-naming=${lib.trivial.boolToString isDarwin}
      install -Dm644 "$TMPDIR/rex-agent-home/.agents/skills/rex/SKILL.md" \
        "$out/share/rex/skills/rex/SKILL.md"
    ''}
  '';

  passthru = {
    inherit serverVersion appBuild;
    inherit (binaryPinPackage "rex") updateScript;
  };

  meta = {
    description = "Terminal multiplexer with a native macOS client and a Linux server";
    homepage = "https://www.superlogical.com/rex";
    license = lib.licenses.unfree;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    maintainers = [ lib.maintainers._4evy ];
    platforms = lib.attrsets.attrNames pins.hashes;
    mainProgram = "rex";
  };
}
