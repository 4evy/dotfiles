{
  lib,
  stdenvNoCC,
  fetchurl,
  installShellFiles,
  autoPatchelfHook,
  stdenv,
  dotfilesPackageUpdaters,
}:
let
  pin = lib.trivial.importJSON ../../data/nix/mitos.json;
  inherit (stdenvNoCC.hostPlatform) isLinux system;
  inherit (pin.assets.${system}) target hash;
  desktop = lib.attrsets.mapAttrs (
    path: digest:
    fetchurl {
      url = "https://raw.githubusercontent.com/mitos-editor/mitos/${pin.version}/${path}";
      hash = digest;
    }
  ) pin.desktop;
in
stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "mitos";
  inherit (pin) version;

  src = fetchurl {
    url = "https://github.com/mitos-editor/mitos/releases/download/${finalAttrs.version}/mitos-${finalAttrs.version}-${target}.tar.xz";
    inherit hash;
  };

  nativeBuildInputs = [ installShellFiles ] ++ lib.lists.optional isLinux autoPatchelfHook;
  buildInputs = lib.lists.optional isLinux stdenv.cc.cc.lib;
  dontBuild = true;
  dontStrip = true;

  # Mitos looks for its bundled runtime beside the resolved executable
  installPhase = ''
    runHook preInstall
    mkdir -p "$out/bin" "$out/libexec/mitos"
    cp -R ms runtime "$out/libexec/mitos/"
    ln -s ../libexec/mitos/ms "$out/bin/ms"
    ln -s ms "$out/bin/hx"
    ln -s ms "$out/bin/mi"
    installShellCompletion contrib/completion/ms.{bash,fish,zsh}
    ${lib.strings.optionalString isLinux ''
      install -Dm644 ${desktop."contrib/Mitos.desktop"} "$out/share/applications/Mitos.desktop"
      install -Dm644 ${
        desktop."contrib/Mitos.appdata.xml"
      } "$out/share/metainfo/com.github.matoous.Mitos.metainfo.xml"
      install -Dm644 ${
        desktop."book/theme/favicon.svg"
      } "$out/share/icons/hicolor/scalable/apps/Mitos.svg"
    ''}
    runHook postInstall
  '';

  passthru.updateScript = dotfilesPackageUpdaters.binaryPin "mitos";
  meta = {
    description = "Modal text editor with bundled tree-sitter grammars";
    homepage = "https://mitos.computer";
    license = lib.licenses.mpl20;
    mainProgram = "ms";
    platforms = lib.attrsets.attrNames pin.assets;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
})
