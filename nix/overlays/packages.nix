{ inputs, lib }:
final: _prev:
let
  inherit (final)
    callPackage
    dotfilesPackageUpdaters
    hyper-window-tiling
    stdenv
    unstable
    ;
  inherit (stdenv.hostPlatform) system;
  inherit (dotfilesPackageUpdaters) withInputs;
  inherit (hyper-window-tiling) gnome kde;
  aiPackages = inputs.ai.packages.${system};
  setupPackages = callPackage ../../tools/setup/package.nix { };
  darwinTools = callPackage ../../systems/modules/darwin/package.nix { };
in
{
  dotfilesPackageUpdaters = callPackage ../lib/update { };
  /**
    Build a workspace with its production dependency cache and source files

    `workspace` selects a package by name, `files` adds its sources to the
    workspace manifests. Other attributes pass through to `mkDerivation`

    # Type
    `mkDotfilesBunPackage :: AttrSet -> Derivation`

    # Examples
    `(mkDotfilesBunPackage { name = "tools"; workspace = "@dotfiles/tiling"; files = [ ]; }).name`
    returns `"tools"`
  */
  mkDotfilesBunPackage = callPackage ../lib/bun/workspace.nix { };
  dotfiles-workstation = callPackage ../../tools/workstation/package.nix { };
  dotfiles-codesign = withInputs [ "nixpkgs" ] (
    final.writeShellApplication {
      name = "dotfiles-codesign";
      runtimeInputs = lib.attrsets.attrValues {
        inherit (final) coreutils gnugrep openssl;
      };
      text = builtins.readFile ../../systems/modules/darwin/codesign.sh;
    }
  );
  inherit (darwinTools) arctis-volume-keys dotfiles-keyboard dotfiles-permissions;
  inherit (setupPackages) dotfiles-applications dotfiles-homebrew;
  hyper-window-tiling = callPackage ../../tools/tiling/package.nix { };
  rex = callPackage ../../packages/rex/package.nix { };
  super-engineering = callPackage ../../packages/super-engineering/package.nix { };
  toshy-runtime = callPackage ../../packages/toshy/runtime/package.nix {
    source = inputs.toshy;
    revision = inputs._meta.toshy.rev;
    version = inputs._meta.toshy.tag;
    updateScript = dotfilesPackageUpdaters.pins [ "toshy" ];
  };
  aiTools = lib.attrsets.mapAttrs (_: package: withInputs [ "ai" ] package) (
    aiPackages
    // {
      inherit (inputs.ai-source.packages.${system}) ai-javascript farstep-sky;
    }
  );
  bun2nix = withInputs [ "bun2nix" ] inputs.bun2nix.packages.${stdenv.hostPlatform.system}.default;
  inherit (unstable) gh;
  hyper-window-tiling-gnome = gnome;
  hyper-window-tiling-kde = kde;
  super-engineering-native = final.super-engineering.native;
}
