{
  inputs,
  lib,
  pkgs,
  ...
}:
let
  equicord = import ../../../home/applications/discord/equicord { inherit inputs lib; };
  sunbird = import ../../../home/applications/discord/sunbird { inherit inputs lib pkgs; };
in
{
  _class = null;

  programs.nixcord = {
    enable = true;
    discord = {
      electron = {
        enable = true;
        clientMod = "equicord";
        krisp.enable = true;
        commandLineArgs = lib.lists.optionals pkgs.stdenv.hostPlatform.isLinux (
          lib.trivial.importJSON ../../../home/applications/discord/flags.json
        );
      };
      phoenix = {
        enable = true;
        clientMod = "sunbird";
        sunbird.themes = sunbird.themes;
      };
    };
    inherit (equicord) quickCss;
    config = lib.modules.mkMerge [
      equicord.config
      { plugins.sunbird = sunbird.plugins; }
    ];
  };
}
