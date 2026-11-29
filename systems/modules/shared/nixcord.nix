{
  dotfilesEquicordSettings,
  inputs,
  lib,
  pkgs,
  ...
}:
{
  _class = null;

  _module.args.dotfilesEquicordSettings =
    (import ../../../home/applications/discord/equicord {
      inherit inputs;
      inherit (inputs.nixpkgs) lib;
    }).settings;

  programs.nixcord = {
    enable = true;
    discord = {
      vencord.enable = false;
      equicord.enable = true;
      krisp.enable = true;
      commandLineArgs = lib.lists.optionals pkgs.stdenv.hostPlatform.isLinux (
        lib.trivial.importJSON ../../../home/applications/discord/flags.json
      );
    };
    inherit (dotfilesEquicordSettings) quickCss;
    config = dotfilesEquicordSettings.nixcordConfig;
  };
}
