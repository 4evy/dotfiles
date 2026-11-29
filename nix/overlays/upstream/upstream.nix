{ lib }:
final: prev:
let
  inherit (final)
    dotfilesPackageUpdaters
    dotfilesSourcePins
    fetchurl
    unstable
    ;
  inherit (prev) kmscon libtsm;
  inherit (unstable) libnotify python315Packages solaar;
  bunVersion = lib.strings.removePrefix "bun " (
    lib.lists.findFirst (lib.strings.hasPrefix "bun ") (throw "Missing Bun version in .tool-versions") (
      lib.strings.splitString "\n" (lib.trivial.readFile ../../../.tool-versions)
    )
  );
  bunAssets = lib.strings.splitString "\n" (
    lib.strings.removeSuffix "\n" (lib.trivial.readFile ../../../data/nix/bun-assets.tsv)
  );
in
{
  # Keep the managed runtime on the stable release ahead of the nixpkgs pin
  bun = unstable.bun.overrideAttrs (
    finalAttrs: previous: {
      version = bunVersion;
      src = finalAttrs.passthru.sources.${unstable.stdenvNoCC.hostPlatform.system};
      passthru = previous.passthru // {
        updateScript = dotfilesPackageUpdaters.binaryPin "bun";
        sources = lib.attrsets.listToAttrs (
          lib.lists.map (
            row:
            let
              fields = lib.strings.splitString "\t" row;
              archive = lib.lists.elemAt fields 1;
            in
            lib.attrsets.nameValuePair (lib.lists.head fields) (fetchurl {
              url = "https://github.com/oven-sh/bun/releases/download/bun-v${finalAttrs.version}/${archive}.zip";
              sha256 = lib.lists.elemAt fields 2;
            })
          ) bunAssets
        );
      };
    }
  );

  solaar =
    (solaar.override {
      python3Packages = python315Packages;
    }).overrideAttrs
      (previous: {
        passthru = (previous.passthru or { }) // {
          updateScript = dotfilesPackageUpdaters.flakeInputs [ "nixpkgs-unstable" ];
        };
        patches = (previous.patches or [ ]) ++ [ ../../../packages/solaar/tray.patch ];
        # Desktop notifications load Notify's typelib through the GTK wrapper
        preFixup = (previous.preFixup or "") + ''
          makeWrapperArgs+=(--prefix GI_TYPELIB_PATH : "${libnotify}/lib/girepository-1.0")
        '';
      });

  libtsm = libtsm.overrideAttrs (old: {
    version = lib.lists.head (
      lib.strings.match ".*version: '([^']+)'.*" (
        lib.trivial.readFile "${dotfilesSourcePins.libtsm.outPath}/meson.build"
      )
    );
    src = dotfilesSourcePins.libtsm.outPath;
    passthru = (old.passthru or { }) // {
      updateScript = dotfilesSourcePins.libtsm.updateScript;
    };
  });

  kmscon = (kmscon.override { inherit (final) libtsm; }).overrideAttrs (
    _finalAttrs: previousAttrs: {
      version =
        lib.lists.head (
          lib.strings.match ".*project\\([[:space:]]*'kmscon',[[:space:]]*'c',[[:space:]]*version: '([^']+)'.*" (
            lib.trivial.readFile "${dotfilesSourcePins.kmscon.outPath}/meson.build"
          )
        )
        + "-unstable-${lib.strings.substring 0 8 dotfilesSourcePins.kmscon.revision}";
      src = dotfilesSourcePins.kmscon.outPath;
      passthru = (previousAttrs.passthru or { }) // {
        updateScript = dotfilesSourcePins.kmscon.updateScript;
      };
      mesonFlags = (previousAttrs.mesonFlags or [ ]) ++ [ "-Dtests=false" ];
      doCheck = false;
      doInstallCheck = false;
    }
  );
}
