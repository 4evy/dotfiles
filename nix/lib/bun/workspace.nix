{
  lib,
  stdenvNoCC,
  bun,
  bun2nix,
  dotfilesPackageUpdaters,
}:
let
  root = ../../..;
  workspaces = (lib.trivial.importJSON ../../../package.json).workspaces.packages;
  manifests = lib.lists.map (path: root + "/${path}/package.json") workspaces;
in
lib.customisation.extendMkDerivation {
  constructDrv = stdenvNoCC.mkDerivation;
  excludeDrvArgNames = [
    "workspace"
    "files"
  ];
  extendDrvArgs =
    _:
    {
      workspace,
      files,
      nativeBuildInputs ? [ ],
      passthru ? { },
      ...
    }:
    {
      src = lib.fileset.toSource {
        inherit root;
        fileset = lib.fileset.unions (
          [
            ../../../package.json
            ../../../bun.lock
          ]
          ++ manifests
          ++ files
        );
      };
      bunDeps = bun2nix.fetchBunDeps {
        bunNix = import ./locked-packages.nix {
          inherit lib workspace;
          inherit (stdenvNoCC) hostPlatform;
        };
      };
      bunInstallFlags = [
        "--frozen-lockfile"
        "--offline"
        "--production"
        "--filter=${workspace}"
        "--linker=hoisted"
        "--backend=copyfile"
      ];
      strictDeps = true;
      nativeBuildInputs = [
        bun
        bun2nix.hook
      ]
      ++ nativeBuildInputs;
      passthru = passthru // {
        updateScript = dotfilesPackageUpdaters.localWorkspace;
      };
    };
}
