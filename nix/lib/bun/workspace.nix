{ lib, bun2nix }:
let
  root = ../../..;
  rootManifest = ../../../package.json;
  workspaces = (lib.trivial.importJSON rootManifest).workspaces.packages;
  workspaceManifests = lib.fileset.unions (
    lib.lists.map (workspace: root + "/${workspace}/package.json") workspaces
  );

  # bun.nix copies workspace paths independently of each derivation's src
  # Keep runtime records and unrelated workspace files out of the cache
  dependencySource = lib.fileset.toSource {
    inherit root;
    fileset = lib.fileset.union workspaceManifests ../../../bun.nix;
  };
in
{
  bunDeps = bun2nix.fetchBunDeps { bunNix = "${dependencySource}/bun.nix"; };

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
