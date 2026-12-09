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
  writeShellApplication,
  coreutils,
  curl,
  jq,
  nix,
  python3,
}:
let
  inherit (stdenvNoCC) buildPlatform hostPlatform;
  inherit (hostPlatform) isDarwin isLinux system;
  canExecute = buildPlatform.canExecute hostPlatform;
  inherit (import ../../lib/nix/update-script.nix { inherit lib; })
    prefetchHash
    replaceFileFromCommand
    ;
  pins = lib.trivial.importJSON ./sources.json;
  serverVersion = pins.server.version;
  serverRev = pins.server.rev;
  appVersion = pins.app.version;
  appBuild = pins.app.build;
  appBundle = "Rex.app";
  serverArtifacts = {
    aarch64-darwin = "rex-darwin-arm64.zip";
    x86_64-linux = "rex-linux-amd64.tar.gz";
    aarch64-linux = "rex-linux-arm64.tar.gz";
  };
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
      url = "https://blob.superlogical.com/download/rex/snapshot/${serverRev}/${serverArtifacts.${system}}";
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

    postFixup =
      import ./terminfo.nix {
        inherit lib isDarwin canExecute;
        tic = lib.meta.getExe' buildPackages.ncurses "tic";
        bundle = fetchurl {
          url = "https://pkgs.superlogical.com/rex/nix/snapshot/${serverVersion}.tar.gz";
          hash = pins.server.supportHash;
        };
      }
      + ''
        # Hjem exposes both terminfo layouts, regardless of tic's native layout
        cd "$terminfo/share/terminfo"
        if [[ ! -d x ]]; then
          ln -s 78 x
          ln -s 72 r
        elif [[ ! -d 78 ]]; then
          ln -s x 78
          ln -s r 72
        fi
      '';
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
    updateScript = lib.meta.getExe (writeShellApplication {
      name = "update-rex";
      runtimeInputs = [
        coreutils
        curl
        jq
        nix
        python3
      ];
      text = ''
        file=packages/rex/sources.json
        release=$(curl -fsSL https://blob.superlogical.com/api/releases/rex/snapshot)
        version=$(jq -er '.version' <<< "$release")
        rev=$(jq -er '.commit' <<< "$release")
        app=$(curl -fsSL https://blob.superlogical.com/public/rex-app/snapshot-arm64/appcast.xml |
          python3 -c '
        import json
        import sys
        import xml.etree.ElementTree as ET

        item = ET.parse(sys.stdin).find("channel/item")
        ns = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
        json.dump({
            "version": item.findtext(ns + "shortVersionString"),
            "build": item.findtext(ns + "version"),
            "url": item.find("enclosure").attrib["url"],
        }, sys.stdout)
        ' | jq -e 'select(.version and .build and .url)')
        app_url=$(jq -er '.url' <<< "$app")
        app_hash=$(${prefetchHash { url = ''"$app_url"''; }})
        support_hash=$(${
          prefetchHash {
            url = ''"https://pkgs.superlogical.com/rex/nix/snapshot/$version.tar.gz"'';
          }
        })
        hashes='{}'

        ${lib.strings.concatMapAttrsStringSep "\n" (target: filename: ''
          url=$(jq -er --arg filename ${lib.strings.escapeShellArg filename} \
            '.artifacts[] | select(.filename == $filename) | .downloadUrl' <<< "$release")
          hash=$(${prefetchHash { url = ''"$url"''; }})
          hashes=$(jq --arg system ${lib.strings.escapeShellArg target} --arg hash "$hash" \
            '. + {($system): $hash}' <<< "$hashes")
        '') serverArtifacts}

        # Publish one complete pin set only after every prefetch succeeds
        ${replaceFileFromCommand {
          target = ''"$file"'';
          command = ''
            jq -n --arg version "$version" --arg rev "$rev" \
              --arg support_hash "$support_hash" --argjson app "$app" \
              --arg app_hash "$app_hash" --argjson hashes "$hashes" '{
                server: {version: $version, rev: $rev, supportHash: $support_hash},
                app: ($app | del(.url) | .hash = $app_hash),
                hashes: $hashes
              }'
          '';
        }}
      '';
    });
  };

  meta = {
    description = "Terminal multiplexer with a native macOS client and a Linux server";
    homepage = "https://www.superlogical.com/rex";
    license = lib.licenses.unfree;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    maintainers = [ lib.maintainers._4evy ];
    platforms = lib.attrsets.attrNames serverArtifacts;
    mainProgram = "rex";
  };
}
