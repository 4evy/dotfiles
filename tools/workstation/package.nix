{
  lib,
  stdenvNoCC,
  bun,
  bun2nix,
  makeBinaryWrapper,
  gjs,
  glib,
  flatpak,
  aiTools,
  dotfilesPackageUpdaters,
}:
let
  metadata = lib.trivial.importJSON ./package.json;
  workspace = import ../../nix/lib/bun/workspace.nix { inherit lib bun2nix; };
  inherit (aiTools) farstep-desktop;
  inherit (bun2nix) hook;
  wrapperArgs = lib.lists.optionals stdenvNoCC.hostPlatform.isLinux [
    "--prefix"
    "PATH"
    ":"
    (lib.strings.makeBinPath [
      gjs
      farstep-desktop
    ])
    "--prefix"
    "GI_TYPELIB_PATH"
    ":"
    (lib.strings.makeSearchPath "lib/girepository-1.0" [
      (lib.attrsets.getLib glib)
      flatpak
    ])
  ];
in
stdenvNoCC.mkDerivation {
  pname = "workstation";
  inherit (metadata) version;
  src = workspace.mkSource [
    ./tsconfig.json
    ../../tsconfig.json
    ./src
    ./assets
    ../../lib/typescript
    ../../home/theme/palette/ansi.json
    ../../home/theme/palette/palette.json
    ../../home/files/.local/lib/typescript/process.ts
    ../../home/files/.local/lib/typescript/runtime.ts
    ../../home/files/.local/lib/typescript/validation.ts
    ../../home/files/.local/lib/typescript/lsp
  ];
  inherit (workspace) bunDeps;
  nativeBuildInputs = lib.attrsets.attrValues {
    inherit bun hook makeBinaryWrapper;
  };
  strictDeps = true;
  dontRunLifecycleScripts = true;
  dontUseBunBuild = true;
  dontUseBunCheck = true;
  dontUseBunInstall = true;
  bunInstallFlags = [
    "--frozen-lockfile"
    "--offline"
    "--linker=hoisted"
    "--backend=copyfile"
    "--filter=@dotfiles/workstation"
  ];

  buildPhase = ''
    runHook preBuild
    bun build --target=bun --format=esm --minify \
      tools/workstation/src/cli.ts --outfile workstation.js
    bun -e 'import { commandNames } from "./tools/workstation/src/registry.ts"; console.log(commandNames.join("\n"))' > commands
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    install -Dm644 workstation.js "$out/libexec/workstation.js"
    makeWrapper ${lib.meta.getExe bun} "$out/bin/workstation" --inherit-argv0 \
      --add-flags "--no-env-file --config=/dev/null" \
      --add-flag "$out/libexec/workstation.js" ${lib.strings.escapeShellArgs wrapperArgs}
    while IFS= read -r command; do
      ln -s workstation "$out/bin/$command"
    done < commands
    runHook postInstall
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    "$out/bin/workstation" --help
    "$out/bin/phone-mirror" --help
    runHook postInstallCheck
  '';

  passthru.updateScript = dotfilesPackageUpdaters.localWorkspace;

  meta = {
    description = "Personal workstation utilities shared across Linux and macOS";
    homepage = "https://github.com/4evy/dotfiles";
    license = lib.licenses.mit;
    mainProgram = "phone-mirror";
    maintainers = [ lib.maintainers._4evy ];
    platforms = [
      "aarch64-darwin"
      "x86_64-linux"
    ];
  };
}
