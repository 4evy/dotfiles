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
  aiPackages = inputs.ai.packages.${stdenv.hostPlatform.system};

  inherit (dotfilesPackageUpdaters) withInputs;
  inherit (aiPackages) ai-tools;
  aiRuntime = ai-tools.override {
    ai-javascript = aiJavaScript;
  };
  inherit (hyper-window-tiling) gnome kde;
  aiJavaScript = callPackage ../../../packages/ai/javascript.nix {
    inherit (aiPackages) ai-app-modules ai-javascript;
  };
in
{
  # Use the managed Bun runtime rather than bypassing its upstream override
  dotfiles-workstation = callPackage ../../../tools/workstation/package.nix { };
  dotfiles-typescript-tools = callPackage ../../../package.nix { };
  equicord-settings = callPackage ../../../home/applications/discord/equicord/package.nix {
    inherit inputs;
  };
  sunbird-plugins = callPackage ../../../home/applications/discord/sunbird {
    inherit inputs;
  };
  hyper-window-tiling = callPackage ../../../tools/tiling/package.nix { };
  rex = callPackage ../../../packages/rex/package.nix {
    recipes = inputs.source-rex-nixpkgs + "/pkgs/by-name/re";
  };
  super-engineering = callPackage ../../../packages/super-engineering/package.nix { };
  toshy-runtime = callPackage ../../../packages/toshy/runtime/package.nix { };
  aiTools = lib.attrsets.mapAttrs (_: package: withInputs [ "ai" ] package) (
    aiPackages
    // {
      ai-javascript = aiJavaScript;
      ai-tools = aiRuntime;
    }
  );
  bun2nix = withInputs [ "bun2nix" ] inputs.bun2nix.packages.${stdenv.hostPlatform.system}.default;
  inherit (unstable) gh;
  hyper-window-tiling-gnome = gnome;
  hyper-window-tiling-kde = kde;
  super-engineering-native = final.super-engineering.native;
}
