{
  inputs,
  lib,
  withSystem,
  ...
}:
{
  _class = "flake";

  flake.lib = {
    /**
      Build public Hjem files and hooks for the host described by `runtimeJSON`

      # Type
      `hjemHome :: String -> Derivation`

      # Examples
      `(hjemHome ''{"system":"aarch64-darwin","environment":{}}'').name`
      returns `"hjem-home"`
    */
    hjemHome =
      runtimeJSON:
      let
        runtime = lib.strings.fromJSON runtimeJSON;
      in
      withSystem runtime.system (
        { pkgs, ... }:
        import ../../home/deploy/nix/home.nix {
          inherit pkgs inputs;
          inherit (runtime) environment;
        }
      );
  };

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
    packages.hjem-files = import ../../home/deploy/nix/home.nix { inherit pkgs inputs; };
  };
}
