{ inputs, lib }:
final: _prev:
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
    unstable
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
    Run `package`'s main program and `aliases` with host drivers outside NixOS

    # Type
    `hostGraphics :: Derivation -> [String] -> Derivation`

    # Examples
    `(hostGraphics upstreamHelium [ "helium" ]).meta.mainProgram` returns `"helium-browser"`
  */
  hostGraphics =
    package: aliases:
    if stdenv.hostPlatform.isDarwin then
      package
    else
      symlinkJoin {
        name = "${package.name}-host-graphics";
        paths = [ package ];
        inherit (package) meta passthru;
        postBuild = lib.strings.concatMapStringsSep "\n" (
          name:
          let
            executable = lib.meta.getExe' package name;
            wrapper = writeShellApplication {
              inherit name;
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
          ''ln -sf ${lib.meta.getExe wrapper} "$out/bin/${name}"''
        ) ([ package.meta.mainProgram ] ++ aliases);
      };
in
{
  nix-gl-host = withInputs [ "source-nix-gl-host" ] (
    (callPackage (inputs.source-nix-gl-host + "/default.nix") { }).overrideAttrs (
      old:
      let
        date = inputs.source-nix-gl-host.lastModifiedDate;
      in
      {
        version = "${old.version}-unstable-${lib.strings.substring 0 4 date}-${lib.strings.substring 4 2 date}-${lib.strings.substring 6 2 date}";
        src = inputs.source-nix-gl-host.outPath;
        # Keep upstream tests without pulling formatters into the build
        nativeBuildInputs = [ ];
        buildInputs = [ final.unstable.python315 ];
        nativeCheckInputs = [ final.unstable.python315 ];
        checkPhase = ''
          runHook preCheck
          python3.15 src/nixglhost_test.py
          runHook postCheck
        '';
        meta = old.meta // {
          description = "Expose host NVIDIA graphics libraries to Nix applications";
          homepage = "https://github.com/numtide/nix-gl-host";
          license = lib.licenses.asl20;
          platforms = lib.systems.doubles.linux;
        };
      }
    )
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
  # The main channel still ships Kanata 1.12 and its older driver protocol
  kanata = withInputs [ "nixpkgs-unstable" ] unstable.kanata;
  nib = withInputs [ "source-nib" ] (
    (callPackage (inputs.source-nib + "/nix/package.nix") { }).overrideAttrs (previous: {
      patches = (previous.patches or [ ]) ++ [ ../../packages/nib/zed-nil-settings.patch ];
    })
  );
  tweezle = withInputs [ "tweezle" ] (callPackage (inputs.tweezle + "/nix/package.nix") { });
  yt-dlp-script = withInputs [ "eupkgs" ] yt-dlp-script;
}
