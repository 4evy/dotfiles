{
  lib,
  bun2nix,
  hostPlatform,
  workspace,
}:
let
  root = ../../..;
  rootManifest = ../../../package.json;
  workspaces = (lib.trivial.importJSON rootManifest).workspaces.packages;
  workspaceManifests = lib.fileset.unions (
    lib.lists.map (workspace: root + "/${workspace}/package.json") workspaces
  );
in
{
  bunDeps = bun2nix.fetchBunDeps {
    bunNix =
      { callPackage, fetchurl }:
      let
        packages = callPackage ../../../bun.nix { inherit fetchurl; };
        keys = import ./locked-packages.nix { inherit lib hostPlatform workspace; };
      in
      lib.genAttrs keys (key: packages.${key});
  };

  bunInstallFlags = [
    "--frozen-lockfile"
    "--offline"
    "--production"
    "--filter=${workspace}"
    "--linker=hoisted"
    "--backend=copyfile"
  ];

  /**
    Assemble a Bun build's source from its own inputs and the workspace manifests

    # Type
    `mkSource :: [FileSet | Path] -> SourceLike`

    # Examples
    `mkSource [ ./src ]` includes `./src`, the workspace manifests, and `bun.lock`
  */
  mkSource =
    files:
    lib.fileset.toSource {
      inherit root;
      fileset = lib.fileset.unions (
        [
          workspaceManifests
          rootManifest
          ../../../bun.lock
        ]
        ++ files
      );
    };
}
