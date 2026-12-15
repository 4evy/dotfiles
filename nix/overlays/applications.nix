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
    writeShellApplication
    ;
  # Reuse the Mac's bottled downloader and codecs with the system package set
  yt-dlp-script =
    if stdenv.hostPlatform.isDarwin then
      eupkgs.yt-dlp-script.override {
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
      }
    else
      eupkgs.yt-dlp-script;
  upstreamHelium = eupkgs.helium-browser;
  system = stdenv.hostPlatform.system;
  patched = inputs.patches.packages.${system};

  inherit (dotfilesPackageUpdaters) withInputs;
  inherit (patched) kanata;
  nixcord = import ../../home/applications/discord/hjem.nix {
    inherit inputs;
    pkgs = final;
  };
  heliumPin = lib.trivial.importJSON ../../data/nix/helium-darwin.json;
  inherit (import ../../data/nix/applications.nix) mitosGrammars;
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
        updateScript = dotfilesPackageUpdaters.binaryPin "helium-darwin";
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
  nix-gl-host = callPackage ../../packages/nix-gl-host/package.nix { };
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
  mitos = withInputs [ "source-mitos" ] (
    (callPackage (inputs.source-mitos + "/default.nix") {
      gitRev = inputs.source-mitos.rev;
      grammarOverlays = lib.lists.optionals stdenv.hostPlatform.isLinux [
        # Match Nixpkgs' strict-aliasing workaround for the Haskell grammar on GCC 16
        (
          _grammarFinal: grammarPrev:
          let
            inherit (grammarPrev) haskell;
          in
          lib.attrsets.optionalAttrs (grammarPrev ? haskell) {
            haskell = haskell.overrideAttrs (old: {
              env = (old.env or { }) // {
                NIX_CFLAGS_COMPILE = (old.env.NIX_CFLAGS_COMPILE or "") + " -fno-strict-aliasing";
              };
              passthru = (old.passthru or { }) // {
                updateScript = dotfilesPackageUpdaters.flakeInputs [ "source-mitos" ];
              };
            });
          }
        )
      ];
      /**
        Build the selected grammars, excluding sources that reject public fetches.

        # Inputs

        `grammar`: Upstream grammar descriptor with a `name`.

        # Type

        `includeGrammarIf :: { name :: String; ... } -> Bool`

        # Examples

        ```nix
        includeGrammarIf { name = "lpf"; }
        => false
        ```
      */
      includeGrammarIf =
        grammar:
        (mitosGrammars == null || lib.lists.elem grammar.name mitosGrammars)
        && !(lib.lists.elem grammar.name [
          "lpf"
          "blueprint"
          "t32"
          "rpmspec"
          "nginx"
          "debian"
        ]);
    }).overrideAttrs
      (old: {
        postInstall = (old.postInstall or "") + ''
          ln -s ms "$out/bin/hx"
          ln -s ms "$out/bin/mi"
        '';
      })
  );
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
      gitRev = inputs.source-jj.rev;
    }).overrideAttrs
      {
        doCheck = false;
      }
  );
  kanata-with-cmd = kanata.overrideAttrs (
    old:
    lib.attrsets.optionalAttrs stdenv.hostPlatform.isDarwin {
      # The keyboard service only needs the executable, skip the static library
      cargoBuildFlags = (old.cargoBuildFlags or [ ]) ++ [
        "--bin"
        "kanata"
      ];
    }
    // {
      cargoBuildFeatures = [ "cmd" ];
      cargoCheckFeatures = [ "cmd" ];
      passthru = (old.passthru or { }) // {
        updateScript = dotfilesPackageUpdaters.flakeInputs [ "patches" ];
      };
    }
  );
  tweezle = withInputs [ "tweezle" ] (callPackage (inputs.tweezle + "/nix/package.nix") { });
  yt-dlp-script = withInputs [ "eupkgs" ] yt-dlp-script;
}
