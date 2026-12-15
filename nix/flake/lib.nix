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
      patchStackSources = inputs.patches.stackSources;
      lib = {
        aiCache = inputs.ai.lib.binaryCache;
        darwinBinaries = {
          inherit (inputs.self.packages.aarch64-darwin) jj-patched kanata-with-cmd tweezle;
        };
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
            host = lib.attrsets.optionalAttrs (hostFile != null) (lib.trivial.importJSON hostFile);
          in
          inputs.ai.lib.mkConfigs {
            inherit (runtime) system;
            inherit host;
            overrides.".codex/config.toml" = lib.trivial.importJSON ../../home/data/codex/config.json;
          };
        patchesSource = inputs.patches.outPath;
        checkNames = lib.attrsets.mapAttrs (_: lib.attrsets.attrNames) inputs.self.checks;
        equicordQuickCss = equicord.quickCss;
        # Read Nixcord's JSON input directly, without building the Fedora files
        equicordSettingsJson =
          inputs.self.packages.x86_64-linux.equicord-settings.entries."settings.json".value;
        patchStackSources = inputs.patches.stackSources;
        spectrumBuildData = {
          stackSources = inputs.patches.stackSources;
          config = import ../lib/spectrum.nix {
            inherit lib;
            aiCache = inputs.ai.lib.binaryCache;
          };
        };
        supportedSystems = config.systems;
      };
    };
  };
}
