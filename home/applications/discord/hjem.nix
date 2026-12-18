{ inputs, pkgs }:
let
  inherit (pkgs) lib stdenv;
  # Standalone packages use the same options and validation as the system modules
  inherit
    (lib.modules.evalModules {
      class = "hjem";
      specialArgs = {
        inherit inputs pkgs;
        hjem-lib = inputs.hjem.hjem-lib.${stdenv.hostPlatform.system};
      };
      modules = [
        "${inputs.hjem}/modules/common/user.nix"
        inputs.nixcord.hjemModules.nixcord
        ../../../systems/modules/shared/nixcord.nix
        {
          user = "evy";
          directory = if stdenv.hostPlatform.isDarwin then "/Users/evy" else "/var/home/evy";
          clobberFiles = true;
          # Standalone Discord has always used the stock ASAR
          programs.nixcord.discord.electron.openASAR.enable = false;
        }
      ];
    })
    config
    ;
  inherit (config.programs.nixcord) configDir discord finalPackage;
  # Keep the relative layout for XDG and PHOENIX_HOME overrides at deployment
  directories = {
    equicord = "${configDir}/settings/";
    sunbird = "${discord.phoenix.sunbird.configDir}/";
  };
in
lib.asserts.checkAssertWarn config.assertions config.warnings (
  {
    inherit finalPackage;
  }
  // lib.attrsets.mapAttrs (
    _: directory:
    lib.attrsets.mapAttrs'
      (_: file: lib.attrsets.nameValuePair (lib.strings.removePrefix directory file.target) file.source)
      (
        lib.attrsets.filterAttrs (
          _: file: file.enable && lib.strings.hasPrefix directory file.target
        ) config.files
      )
  ) directories
)
