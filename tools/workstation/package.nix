{
  lib,
  stdenvNoCC,
  unstable,
  bash,
  makeBinaryWrapper,
  gjs,
  glib,
  flatpak,
  dotfilesPackageUpdaters,
}:
let
  inherit (stdenvNoCC.hostPlatform) isLinux;
in
stdenvNoCC.mkDerivation {
  pname = "workstation";
  version = "0.1.0";
  dontUnpack = true;
  strictDeps = true;
  nativeBuildInputs = lib.lists.optional isLinux makeBinaryWrapper;
  buildInputs = [
    bash
    unstable.python315
  ];

  installPhase = ''
    runHook preInstall
    mkdir -p "$out"
    cp -R ${./bin} "$out/bin"
    cp -R ${./libexec} "$out/libexec"
    root="$out/libexec/workstation"
    chmod u+w "$root"
    cp -R ${./assets} "$root/assets"
    chmod -R u+w "$root"
    sed -i '1c#!${lib.meta.getExe' unstable.python315 "python3.15"}' "$root"/*.py
    cp ${../../home/theme/palette/palette.json} "$root/palette.json"
    cp ${../../home/theme/palette/ansi.json} "$root/ansi.json"
    ${lib.strings.optionalString isLinux ''
      makeWrapper ${lib.meta.getExe gjs} "$root/gjs" \
        --prefix GI_TYPELIB_PATH : ${
          lib.strings.makeSearchPath "lib/girepository-1.0" [
            (lib.attrsets.getLib glib)
            flatpak
          ]
        }
    ''}
    runHook postInstall
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    for command in "$out"/bin/*; do
      "$command" --help
    done
    runHook postInstallCheck
  '';

  passthru.updateScript = dotfilesPackageUpdaters.localWorkspace;

  meta = {
    description = "Personal workstation utilities shared across Linux and macOS";
    homepage = "https://github.com/4evy/dotfiles";
    license = lib.licenses.mit;
    mainProgram = "workstation";
    maintainers = [ lib.maintainers._4evy ];
    platforms = [
      "aarch64-darwin"
      "x86_64-linux"
    ];
  };
}
