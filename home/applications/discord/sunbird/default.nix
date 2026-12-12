{
  inputs,
  lib,
  pkgs,
}:
let
  components = [
    "always-expand-roles"
    "call-timer"
    "clear-urls"
    "disable-call-idle"
    "gif-paste"
    "hide-composer-buttons"
    "member-count"
    "new-guild-settings"
    "no-blocked-messages"
    "no-f1"
    "no-pending-count"
    "no-profile-themes"
    "platform-indicators"
    "questify"
    "read-all"
    "relationship-notifier"
    "server-list-indicators"
    "show-timeout-duration"
    "silent-typing"
    "translate"
    "valid-user"
    "view-icons"
    "voice-indicator"
  ];
in
{
  enable = true;
  config.plugins =
    lib.attrsets.genAttrs components (_: {
      enable = true;
    })
    // {
      bigger-stream-preview.enable = !pkgs.stdenv.hostPlatform.isDarwin;
      message-logger = {
        enable = true;
        ignoreBots = true;
        ignoreSelf = true;
      };
      desktop-themes = {
        enable = true;
        theme = "file:catppuccin-custom.theme.css";
      };
    };
  config.themes.catppuccin-custom = pkgs.callPackage ./theme.nix { inherit inputs; };
}
