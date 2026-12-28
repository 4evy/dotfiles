{
  lib,
  glib,
  mkDotfilesBunPackage,
}:
let
  package = lib.trivial.importJSON ./package.json;
  extensionUuid = (lib.trivial.importJSON ./gnome/metadata.json).uuid;
  pluginId = (lib.trivial.importJSON ./kde/metadata.json).KPlugin.Id;

  /**
    Bundle a tiling extension for `desktop` with its metadata and install path

    # Type
    `extension :: String -> AttrSet -> Derivation`

    # Examples
    `extension "gnome" { pname = "tiling"; directory = "gnome"; passthru = { }; description = "Tiling"; }`
    returns the GNOME build installed under `$out/share/gnome`
  */
  extension =
    desktop:
    {
      pname,
      directory,
      passthru,
      description,
    }:
    mkDotfilesBunPackage {
      inherit pname passthru;
      inherit (package) version;
      workspace = package.name;
      files = [
        ./bindings.json
        ./gnome/metadata.json
        ./kde/metadata.json
        ./presets.json
        ./scripts
        ./src
        ./tsconfig.json
      ];
      nativeBuildInputs = lib.lists.optional (desktop == "gnome") glib;
      buildPhase = ''
        runHook preBuild
        bun run --cwd tools/tiling build:${desktop}
        runHook postBuild
      '';
      installPhase = ''
        runHook preInstall
        cd tools/tiling
        dest="$out/share/${directory}"
        mkdir -p "$dest"
        cp -R dist/${desktop}/. "$dest/"
        install -m644 ${desktop}/metadata.json "$dest/"
        ${lib.strings.optionalString (desktop == "gnome") ''glib-compile-schemas "$dest/schemas"''}
        runHook postInstall
      '';
      meta = {
        inherit description;
        homepage = "https://github.com/4evy/dotfiles";
        license = lib.licenses.mit;
        maintainers = [ lib.maintainers._4evy ];
        platforms = lib.systems.doubles.linux;
      };
    };
in
{
  gnome = extension "gnome" {
    pname = "gnome-shell-extension-hyper-window-tiling";
    directory = "gnome-shell/extensions/${extensionUuid}";
    passthru = { inherit extensionUuid; };
    description = "Hyper-key window tiling extension for GNOME Shell";
  };
  kde = extension "kde" {
    pname = "kwin-script-hyper-window-tiling";
    directory = "kwin/scripts/${pluginId}";
    passthru = { inherit pluginId; };
    description = "Hyper-key window tiling script for KDE Plasma";
  };
}
