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
in
{
  dotfilesPackageUpdaters = callPackage ../lib/update { };
  dotfiles-workstation = callPackage ../../tools/workstation/package.nix { };
  dotfiles-codesign = final.writeShellApplication {
    name = "dotfiles-codesign";
    runtimeInputs = lib.attrsets.attrValues {
      inherit (final) coreutils gnugrep openssl;
    };
    text = builtins.readFile ../../systems/modules/darwin/codesign.sh;
  };
  dotfiles-permissions = callPackage ../../systems/modules/darwin/package.nix { };
  # Use the managed Bun runtime rather than bypassing its upstream override
  dotfiles-typescript-tools = callPackage ../../package.nix { };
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
