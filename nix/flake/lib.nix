{
  config,
  inputs,
  lib,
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
        darwinBinaries = {
          inherit (inputs.self.packages.aarch64-darwin) jj-patched kanata tweezle;
        };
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
