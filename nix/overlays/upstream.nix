{ lib }:
final: _prev:
let
  inherit (final)
    dotfilesPackageUpdaters
    fetchurl
    unstable
    ;
  inherit (unstable) libnotify python315Packages solaar;
  bunVersion = lib.strings.removePrefix "bun " (
    lib.lists.findFirst (lib.strings.hasPrefix "bun ") (throw "Missing Bun version in .tool-versions") (
      lib.strings.splitString "\n" (lib.trivial.readFile ../../.tool-versions)
    )
  );
  bunAssets = lib.strings.splitString "\n" (
    lib.strings.removeSuffix "\n" (lib.trivial.readFile ../../data/nix/bun-assets.tsv)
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
        sources = lib.attrsets.genAttrs' bunAssets (
          row:
          let
            fields = lib.strings.splitString "\t" row;
            archive = lib.lists.elemAt fields 1;
          in
          lib.attrsets.nameValuePair (lib.lists.head fields) (fetchurl {
            url = "https://github.com/oven-sh/bun/releases/download/bun-v${finalAttrs.version}/${archive}.zip";
            sha256 = lib.lists.elemAt fields 2;
          })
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
        patches = (previous.patches or [ ]) ++ [ ../../packages/solaar/tray.patch ];
        # Desktop notifications load Notify's typelib through the GTK wrapper
        preFixup = (previous.preFixup or "") + ''
          makeWrapperArgs+=(--prefix GI_TYPELIB_PATH : "${libnotify}/lib/girepository-1.0")
        '';
      });
}
