{
  stdenvNoCC,
  bun,
  bun2nix,
  lib,
  makeBinaryWrapper,
  dotfilesPackageUpdaters,
}:
let
  workspace = import ../../../nix/lib/bun/workspace.nix { inherit lib bun2nix; };
in
stdenvNoCC.mkDerivation {
  pname = "theme-run";
  version = "0.1.0";

  strictDeps = true;
  src = workspace.mkSource [
    ../../../lib/typescript
    ../../../home/files/.local/lib/typescript/process.ts
    ../../../home/files/.local/lib/typescript/runtime.ts
    ./main.ts
    ./config.ts
    ./launch.ts
    ./process.ts
    ./theme.ts
    ./defaults.toml
  ];
  inherit (workspace) bunDeps;
  nativeBuildInputs = [
    bun
    bun2nix.hook
    makeBinaryWrapper
  ];
  dontRunLifecycleScripts = true;
  dontUseBunBuild = true;
  dontUseBunCheck = true;
  dontUseBunInstall = true;
  bunInstallFlags = [
    "--frozen-lockfile"
    "--offline"
    "--production"
    "--linker=hoisted"
    "--backend=copyfile"
  ];

  buildPhase = ''
    runHook preBuild
    bun build --target=bun --format=esm --minify \
      tools/theme/run/main.ts --outfile theme-run.js
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    install -Dm644 theme-run.js "$out/libexec/theme-run.js"
    makeWrapper ${lib.meta.getExe bun} "$out/bin/theme-run" \
      --argv0 "$out/bin/theme-run" \
      --add-flags "--no-env-file --config=/dev/null" \
      --add-flag "$out/libexec/theme-run.js"
    runHook postInstall
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    "$out/bin/theme-run" --version
    COLOR_SCHEME=dark THEME_RUN_CONFIG= "$out/bin/theme-run" --print-theme-no-terminal
    runHook postInstallCheck
  '';

  passthru.updateScript = dotfilesPackageUpdaters.localWorkspace;

  meta = {
    description = "Theme-aware launcher for terminal applications";
    homepage = "https://github.com/4evy/dotfiles";
    license = lib.licenses.mit;
    mainProgram = "theme-run";
    maintainers = [ lib.maintainers._4evy ];
    platforms = bun.meta.platforms;
  };
}
