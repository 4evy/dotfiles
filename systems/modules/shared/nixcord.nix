{
  inputs,
  lib,
  pkgs,
  ...
}:
let
  inherit (import ../../../home/applications/discord/equicord { inherit inputs lib; }) settings;
in
{
  _class = null;

  programs.nixcord = {
    enable = true;
    discord = {
      enable = true;
      vencord.enable = false;
      equicord.enable = true;
      krisp.enable = true;
      commandLineArgs = lib.lists.optionals pkgs.stdenv.hostPlatform.isLinux (
        lib.trivial.importJSON ../../../home/applications/discord/flags.json
      );
      phoenix = {
        enable = true;
        sunbird.enable = true;
      };
    };
    inherit (settings) quickCss;
    config = settings.nixcordConfig;
  };
}
