{
  lib,
  stdenvNoCC,
  bun,
  bun2nix,
  makeBinaryWrapper,
  dotfilesPackageUpdaters,
}:
let
  root = ./.;
  workspace = import ./nix/lib/bun/workspace.nix {
    inherit lib bun2nix;
    inherit (stdenvNoCC) hostPlatform;
    workspace = "@dotfiles/repo-tools";
  };
  entrypoints = (lib.trivial.importJSON ./package.json).bin;
in
stdenvNoCC.mkDerivation {
  name = "dotfiles-typescript-tools";
  src = workspace.mkSource (
    [
      ./lib/typescript
      ./nix/lib/bun/repo-tools/build.ts
      ./home/files/.local/lib/typescript/process.ts
      ./home/files/.local/lib/typescript/runtime.ts
      ./Brewfile
      ./data/homebrew/bundle.json
      ./data/homebrew/tools.json
      ./data/rustdesk/options.json
      ./data/macos/permissions.json
      ./systems/modules/darwin/cli.ts
      ./systems/modules/darwin/permissions
    ]
    ++ lib.lists.map (path: root + "/${path}") (lib.attrsets.attrValues entrypoints)
  );
  inherit (workspace) bunDeps bunInstallFlags;
  nativeBuildInputs = [
    bun
    bun2nix.hook
    makeBinaryWrapper
  ];
  strictDeps = true;
  dontRunLifecycleScripts = true;
  dontUseBunBuild = true;
  dontUseBunCheck = true;
  dontUseBunInstall = true;

  buildPhase = ''
    runHook preBuild
    mkdir -p "$out/libexec" "$out/bin"
    bun --no-install nix/lib/bun/repo-tools "$out/libexec"
    ${lib.concatMapStringsSep "\n" (name: ''
      makeWrapper ${lib.meta.getExe bun} "$out/bin/${name}" \
        --add-flag "$out/libexec/${name}.js" \
        --set-default DOTFILES_REPO "$out/share/dotfiles"
    '') (builtins.attrNames entrypoints)}
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    install -Dm644 Brewfile "$out/share/dotfiles/Brewfile"
    install -Dm644 data/homebrew/bundle.json "$out/share/dotfiles/data/homebrew/bundle.json"
    install -Dm644 data/homebrew/tools.json "$out/share/dotfiles/data/homebrew/tools.json"
    runHook postInstall
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    ${lib.strings.concatMapStringsSep "\n" (name: ''"$out/bin/${name}" --help'') (
      lib.attrsets.attrNames entrypoints
    )}
    runHook postInstallCheck
  '';

  passthru.updateScript = dotfilesPackageUpdaters.localWorkspace;

  meta = {
    description = "Bundled Effect-native activation and hardware tools";
    license = lib.licenses.mit;
    platforms = [
      "aarch64-darwin"
      "x86_64-linux"
    ];
  };
}
