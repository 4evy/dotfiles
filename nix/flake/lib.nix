{
  config,
  inputs,
  lib,
  withSystem,
  ...
}:
let
  equicord = import ../../home/applications/discord/equicord { inherit inputs lib; };
in
{
  _class = "flake";

  options.flake.lib = lib.options.mkOption {
    type = lib.types.lazyAttrsOf lib.types.raw;
    default = { };
    description = "Repository library functions and metadata";
  };

  config = {
    flake = {
      lib = {
        aiCache = inputs.ai.lib.binaryCache;
        # Public runtime closures only, never host generations or Discord clients
        cachePackages = lib.attrsets.genAttrs config.systems (
          system:
          withSystem system (
            { pkgs, self', ... }:
            let
              inherit (inputs.nixcord.overlays.default pkgs pkgs) nixcord;
            in
            {
              inherit (self'.packages)
                hjem
                jj-patched
                kanata
                nib
                tweezle
                ;
              # Match the modules' host Nixpkgs rather than Nixcord's CI pin
              inherit (nixcord) equicord sunbird;
            }
            // lib.attrsets.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
              inherit (self'.packages) nix-gl-host;
            }
            // lib.attrsets.optionalAttrs pkgs.stdenv.hostPlatform.isDarwin {
              inherit (self'.packages) arctis-volume-keys dotfiles-keyboard dotfiles-permissions;
            }
          )
        );
        checkNames = lib.attrsets.mapAttrs (_: lib.attrsets.attrNames) inputs.self.checks;
        equicordQuickCss = equicord.quickCss;
        # Read Nixcord's JSON input directly, without building the Fedora files
        equicordSettingsJson =
          inputs.self.packages.x86_64-linux.equicord-settings.entries."settings.json".value;
        spectrumBuildData = import ../lib/spectrum.nix { inherit lib inputs; };
        supportedSystems = config.systems;
      };
    };
  };
}
