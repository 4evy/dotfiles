{
  lib,
  inputs,
  config,
  ...
}:
let
  flakeInputs = lib.attrsets.filterAttrs (_: input: (input._type or null) == "flake") inputs;
  nixPathEntries = lib.attrsets.mapAttrsToList (n: _: "${n}=flake:${n}") flakeInputs;
  lock = lib.trivial.importJSON ../../../flake.lock;
  rootInputs = lock.nodes.${lock.root}.inputs;
  githubTokenFile = config.local.nix.githubTokenFile;
in
{
  options.local.nix.githubTokenFile = lib.options.mkOption {
    type = lib.types.nullOr lib.types.externalPath;
    default = null;
    example = "/run/secrets/github-token";
    description = ''
      Optional Nix configuration fragment containing GitHub access-token
      settings. The file is included at runtime and must not be copied into
      the Nix store.
    '';
  };

  options.local.nix.offlineRegistryInputs = lib.options.mkOption {
    type = lib.types.listOf (lib.types.enum (lib.attrsets.attrNames flakeInputs));
    default = lib.attrsets.attrNames flakeInputs;
    defaultText = lib.options.literalMD "All top-level flake inputs.";
    example = [
      "nixpkgs"
      "nixpkgs-unstable"
    ];
    description = ''
      Registry aliases whose sources must remain available offline after
      garbage collection. Other locked aliases can be fetched on demand.
    '';
  };

  config = {
    nix = {
      extraOptions = lib.modules.mkIf (githubTokenFile != null) "!include ${toString githubTokenFile}";

      # Keep login-shell NIX_PATH and nix.conf on the same input mappings
      nixPath = nixPathEntries;

      settings =
        (import ../../../nix/lib/cache.nix {
          inherit lib;
          platform = "nixos";
          aiCache = inputs.ai.lib.binaryCache;
        })
        // {
          trusted-users = [
            config.local.user.name
          ];
          experimental-features = [
            "flakes"
            "nix-command"
            "parallel-eval"
          ];
          builders-use-substitutes = true;
          # Append public caches without replacing Determinate's and Nix's
          # defaults. Keeping build-time-only outputs would also prevent
          # Determinate Nixd's managed garbage collector from reclaiming them.
          nix-path = config.nix.nixPath;
          flake-registry = lib.modules.mkIf config.nixpkgs.hostPlatform.isLinux "";
        };

      # Preserve every alias, but root only the sources needed after offline GC
      registry = lib.attrsets.mapAttrs (
        name: flake:
        let
          node = rootInputs.${name} or null;
          locked = if builtins.isString node then lock.nodes.${node}.locked else { };
        in
        if
          lib.lists.elem name config.local.nix.offlineRegistryInputs
          || !(locked ? narHash)
          || locked.narHash != (flake.narHash or null)
          || (locked.rev or null) != (flake.rev or null)
          || (locked.lastModified or null) != (flake.lastModified or null)
        then
          # self and overridden inputs must still resolve to their actual source
          { inherit flake; }
        else
          { to = locked; }
      ) flakeInputs;
    };
  };
}
