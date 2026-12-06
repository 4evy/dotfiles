{
  config,
  inputs,
  lib,
  withSystem,
  ...
}:
let
  equicord = import ../../home/applications/discord/equicord { inherit inputs lib; };
  inherit (import ../../data/nix/applications.nix) darwin;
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
      patchStackSources = inputs.patches.stackSources;
      lib = {
        /**
          Select AI bridge settings for the requested host system

          # Type
          `ghidraIntegration :: String -> { aiHost :: AttrSet; aiOverrides :: AttrSet; }`

          # Examples
          With the Darwin suite disabled, `ghidraIntegration "aarch64-darwin"`
          returns `{ aiHost = {}; aiOverrides = {}; }`
        */
        ghidraIntegration =
          system:
          withSystem system (
            { config, pkgs, ... }:
            if !pkgs.stdenv.hostPlatform.isDarwin || darwin.ghidra then
              { inherit (config.packages.ghidra-suite) aiHost aiOverrides; }
            else
              {
                aiHost = { };
                aiOverrides = { };
              }
          );
        /**
          Render AI configurations using the followed input and host metadata

          `runtimeJSON` contains `system` and an optional `hostFile` path.
          Without a host file, render only the repository's defaults.

          # Type
          `aiConfigs :: String -> Derivation`

          # Examples
          `aiConfigs ''{"system":"aarch64-darwin","hostFile":"/tmp/host.json"}''`
          returns the package of generated configurations for that host file

          `aiConfigs ''{"system":"aarch64-darwin"}''` renders without host metadata
        */
        aiConfigs =
          runtimeJSON:
          let
            runtime = lib.strings.fromJSON runtimeJSON;
            hostFile = runtime.hostFile or null;
            inherit (inputs.self.lib.ghidraIntegration runtime.system) aiHost aiOverrides;
            host = lib.attrsets.optionalAttrs (hostFile != null) (lib.trivial.importJSON hostFile);
          in
          inputs.ai.lib.mkConfigs {
            inherit (runtime) system;
            # The bridge is selected by the profile, not by an older host file
            host = builtins.removeAttrs host [ "ghidraBridge" ] // aiHost;
            overrides = aiOverrides;
          };
        patchesSource = inputs.patches.outPath;
        checkNames = lib.attrsets.genAttrs config.systems (
          system: lib.attrsets.attrNames inputs.self.checks.${system}
        );
        equicordQuickCss = equicord.quickCss;
        equicordSettingsJson = equicord.settings.jsonConfig;
        patchStackSources = inputs.patches.stackSources;
        spectrumBuildData = {
          stackSources = inputs.patches.stackSources;
          config = import ../lib/spectrum/config.nix { inherit lib; };
        };
        supportedSystems = config.systems;
      };
    };
  };
}
