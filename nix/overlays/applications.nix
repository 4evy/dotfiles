{ inputs, lib }:
final: prev:
let
  inherit (final)
    callPackage
    dotfilesPackageUpdaters
    eupkgs
    fetchurl
    linkFarm
    nix-gl-host
    runCommand
    stdenv
    symlinkJoin
    writeShellApplication
    ;
  # Reuse the Mac's bottled downloader and codecs with the system package set
  yt-dlp-script =
    if stdenv.hostPlatform.isDarwin then
      (eupkgs.yt-dlp-script.override {
        inherit (final)
          bashNonInteractive
          cacert
          coreutils
          jq
          makeWrapper
          shellcheck
          ;
        inherit runCommand;
        ffmpeg-headless = "/opt/homebrew";
        yt-dlp = {
          outPath = "/opt/homebrew";
          version = "homebrew";
        };
      }).overrideAttrs
        (old: {
          # Upstream also uses the wrapper's runtime PATH as build inputs
          buildInputs = lib.lists.filter lib.attrsets.isDerivation old.buildInputs;
        })
    else
      eupkgs.yt-dlp-script;
  upstreamHelium = eupkgs.helium-browser;

  inherit (dotfilesPackageUpdaters) withInputs;
  nixcord = import ../../home/applications/discord/hjem.nix {
    inherit inputs;
    pkgs = final;
  };
  heliumPin = lib.trivial.importJSON ../../data/nix/helium-darwin.json;
  heliumDarwin = upstreamHelium.overrideAttrs (
    finalAttrs: old: {
      inherit (heliumPin) version;
      src = fetchurl {
        url = "https://github.com/imputnet/helium-macos/releases/download/${finalAttrs.version}/${
          lib.strings.replaceString "{version}" finalAttrs.version heliumPin.asset
        }";
        inherit (heliumPin) hash;
      };
      passthru = (old.passthru or { }) // {
        upstreamVersion = finalAttrs.version;
        inherit (dotfilesPackageUpdaters.update-helium-darwin) updateScript;
      };
    }
  );

  /**
    Route the main program and selected aliases through the host graphics
    launcher on Linux outside NixOS. Return the package unchanged on Darwin.

    # Inputs

    `package`: Derivation with `meta.mainProgram` and an updater.
    `aliases`: Additional executable names to wrap.

    # Type

    `hostGraphics :: Derivation -> [String] -> Derivation`

    # Examples

    ```nix
    (hostGraphics (withInputs [ "eupkgs" ] upstreamHelium) [ "helium" ]).meta.mainProgram
    => "helium-browser"
    ```
  */
  hostGraphics =
    package: aliases:
    if stdenv.hostPlatform.isDarwin then
      package
    else
      let
        executables = {
          ${package.meta.mainProgram} = lib.meta.getExe package;
        }
        // lib.attrsets.genAttrs aliases (lib.meta.getExe' package);
      in
      symlinkJoin {
        name = "${package.name}-host-graphics";
        paths = [ package ];
        postBuild = lib.strings.concatMapAttrsStringSep "\n" (
          command: executable:
          let
            wrapper = writeShellApplication {
              name = command;
              bashOptions = [ ];
              text = ''
                if [ -e /etc/NIXOS ]; then
                  exec ${executable} "$@"
                fi
                exec ${lib.meta.getExe nix-gl-host} --driver-directory /usr/lib64 \
                  ${executable} "$@"
              '';
            };
          in
          ''
            rm "$out/bin/${command}"
            ln -s ${lib.meta.getExe wrapper} "$out/bin/${command}"
          ''
        ) executables;
        inherit (package) meta;
        passthru = (package.passthru or { }) // {
          inherit (package) updateScript;
        };
      };
in
{
  nix-gl-host = withInputs [ "source-nix-gl-host" ] (
    callPackage ../../packages/nix-gl-host/package.nix { source = inputs.source-nix-gl-host; }
  );
  helium-browser =
    if stdenv.hostPlatform.isDarwin then
      heliumDarwin
    else
      hostGraphics (withInputs [ "eupkgs" ] upstreamHelium) [ "helium" ];
  helium-configured =
    let
      inherit (final) helium-browser;
      launcher = writeShellApplication {
        name = "helium-configured";
        bashOptions = [ ];
        text = ''
          launcher="$HOME/.local/bin/helium-browser"
          if [ -x "$launcher" ]; then
            exec "$launcher" "$@"
          fi
          exec ${lib.meta.getExe helium-browser} "$@"
        '';
      };
      desktop = runCommand "helium.desktop" { } ''
        substitute ${helium-browser}/share/applications/helium.desktop "$out" \
          --replace-fail 'Exec=${lib.meta.getExe upstreamHelium}' 'Exec=helium'
      '';
    in
    (linkFarm "helium-configured" {
      "bin/helium" = lib.meta.getExe launcher;
      "bin/helium-browser" = lib.meta.getExe launcher;
      "share/applications/helium.desktop" = desktop;
      "share/applications/helium-browser.desktop" = "helium.desktop";
    }).overrideAttrs
      (old: {
        passthru = old.passthru // {
          inherit (helium-browser) updateScript;
        };
      });
  mitos = callPackage ../../packages/mitos/package.nix { };
  nixcord-discord = hostGraphics (withInputs [ "nixcord" ] nixcord.finalPackage.discord) [ ];
  discord-phoenix-sunbird = hostGraphics (withInputs [ "nixcord" ] nixcord.finalPackage.phoenix) [ ];
  equicord-settings = withInputs [ "nixcord" ] (linkFarm "equicord-settings" nixcord.equicord);
  sunbird-plugins = withInputs [ "nixcord" ] (
    linkFarm "sunbird-plugins" (
      nixcord.sunbird
      // {
        # The plugin bundle lives beside the runtime loaded by Phoenix
        phoenix = nixcord.finalPackage.phoenix;
      }
    )
  );
  # Use the fork's CLI package without building a MkDocs site
  jj-patched = withInputs [ "source-jj" ] (
    (callPackage (inputs.source-jj + "/default.nix") {
      gitRev = inputs._meta.source-jj.rev;
    }).overrideAttrs
      {
        doCheck = false;
      }
  );
  # Nixpkgs 1.12 still speaks the older Karabiner driver protocol
  kanata = withInputs [ "source-kanata" ] (
    prev.kanata.overrideAttrs (
      finalAttrs: old: {
        inherit (inputs._meta.source-kanata) version;
        src = inputs.source-kanata;
        cargoDeps = final.rustPlatform.importCargoLock { lockFile = "${finalAttrs.src}/Cargo.lock"; };
        cargoBuildFlags = [
          "--bin"
          "kanata"
        ];
        nativeBuildInputs =
          old.nativeBuildInputs ++ lib.lists.optional stdenv.hostPlatform.isLinux final.pkg-config;
        buildInputs = old.buildInputs ++ lib.lists.optional stdenv.hostPlatform.isLinux final.udev;
        passthru = {
          darwinDriverVersion = inputs._meta.source-karabiner-vhid-package.version;
          darwinDriver = inputs.source-karabiner-vhid-package;
        };
      }
    )
  );
  tweezle = withInputs [ "tweezle" ] (callPackage (inputs.tweezle + "/nix/package.nix") { });
  yt-dlp-script = withInputs [ "eupkgs" ] yt-dlp-script;
}
