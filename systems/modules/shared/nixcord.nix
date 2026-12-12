{
  inputs,
  lib,
  pkgs,
  ...
}:
let
  equicord = import ../../../home/applications/discord/equicord { inherit inputs lib; };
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
        sunbird = import ../../../home/applications/discord/sunbird { inherit inputs lib pkgs; };
      };
    };
    inherit (equicord) config quickCss;
  };
}
