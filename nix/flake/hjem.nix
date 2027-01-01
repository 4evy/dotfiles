{
  inputs,
  lib,
  withSystem,
  ...
}:
{
  _class = "flake";

  # Standalone realizes the package and manifest dependencies from this value
  flake.hjemConfigurations.fedora = withSystem "x86_64-linux" (
    {
      inputs',
      pkgs,
      self',
      ...
    }:
    let
      inherit (import ../../data/nix/applications.nix) fedora;
    in
    import ../../home/deploy/nix {
      inherit pkgs inputs;
      environment = lib.attrsets.genAttrs [
        "HOME"
        "XDG_CONFIG_HOME"
        "XDG_DATA_HOME"
        "XDG_STATE_HOME"
      ] builtins.getEnv;
      packages = lib.attrsets.attrValues (
        {
          inherit (inputs'.hjem.packages) hjem;
          inherit (self'.packages) dotfiles-nix-tools dotfiles-apps dotfiles-user-tools;
        }
        // lib.attrsets.optionalAttrs fedora.chatgpt {
          chatgpt = pkgs.callPackage ../../home/files/.local/share/nix/chatgpt/package.nix { };
        }
      );
    }
  );

  perSystem = { inputs', pkgs, ... }: {
    packages.hjem = pkgs.dotfilesPackageUpdaters.withInputs [ "hjem" ] inputs'.hjem.packages.hjem;
    # Pure builds use the renderer defaults; --impure reads only public host paths
    packages.hjem-files = import ../../home/deploy/nix/home.nix {
      inherit pkgs inputs;
      environment = lib.attrsets.genAttrs [
        "HOME"
        "PATH"
        "HOMEBREW_PREFIX"
        "HJEM_WORKING_TREE"
        "HJEM_PLATFORM"
        "XDG_CONFIG_HOME"
        "XDG_DATA_HOME"
        "XDG_STATE_HOME"
        "PHOENIX_HOME"
        "LIBDISCORD_DATA_DIR"
      ] builtins.getEnv;
    };
  };
}
