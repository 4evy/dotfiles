{
  lib,
  stdenvNoCC,
  fetchurl,
  dpkg,
  installShellFiles,
  autoPatchelfHook,
  stdenv,
  dotfilesPackageUpdaters,
}:
let
  pin = lib.trivial.importJSON ../../data/nix/mitos.json;
  inherit (stdenvNoCC.hostPlatform) isLinux system;
  inherit (pin.assets.${system}) asset hash;
in
stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "mitos";
  inherit (pin) version;

  src = fetchurl {
    url = "https://github.com/mitos-editor/mitos/releases/download/v${finalAttrs.version}/${asset}";
    inherit hash;
  };

  nativeBuildInputs =
    if isLinux then
      [
        dpkg
        autoPatchelfHook
      ]
    else
      [ installShellFiles ];
  buildInputs = lib.lists.optional isLinux stdenv.cc.cc.lib;
  dontBuild = true;
  dontStrip = true;

  # Mitos looks for its bundled runtime beside the resolved executable
  installPhase = ''
    runHook preInstall
    mkdir -p "$out/bin" "$out/libexec"
    ${
      if isLinux then
        ''
          mv usr/lib/mitos "$out/libexec/"
          mv usr/share/zsh/{vendor-completions,site-functions}
          mv usr/share "$out/"
        ''
      else
        ''
          mkdir "$out/libexec/mitos"
          mv ms runtime "$out/libexec/mitos/"
          installShellCompletion contrib/completion/ms.{bash,fish,zsh}
        ''
    }
    ln -s ../libexec/mitos/ms "$out/bin/ms"
    ln -s ms "$out/bin/hx"
    ln -s ms "$out/bin/mi"
    runHook postInstall
  '';

  passthru = { inherit (dotfilesPackageUpdaters.update-mitos) updateScript; };
  meta = {
    description = "Modal text editor with bundled tree-sitter grammars";
    homepage = "https://mitos.computer";
    license = lib.licenses.mpl20;
    mainProgram = "ms";
    platforms = lib.attrsets.attrNames pin.assets;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
})
