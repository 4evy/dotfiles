{
  lib,
  callPackage,
  fetchurl,
  inputs,
  runCommand,
  stdenvNoCC,
}:
let
  inherit (inputs.nixcord.packages.${stdenvNoCC.hostPlatform.system}.sunbird) version;
  catalog = fetchurl {
    url = "https://github.com/sunbird-tools/sunbird/releases/download/v${version}/site.tar.gz";
    hash = "sha256-aCJgeBFKYbQClWjSZNtDOwjdQzTLHWqt303ETGdjBV8=";
  };
  # The release bundles in-tree plugins and the matching external catalog
  components = [
    "always-expand-roles"
    "bigger-stream-preview"
    "call-timer"
    "clear-urls"
    "disable-call-idle"
    "gif-paste"
    "hide-composer-buttons"
    "member-count"
    "message-logger"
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
  files = map (name: "${name}.wasm") components;
  theme = callPackage ./theme.nix { inherit inputs; };
  themeFile = "catppuccin-custom.js";
  package =
    runCommand "sunbird-plugins-${version}"
      {
        passthru = {
          plugins = lib.attrsets.genAttrs (files ++ [ themeFile ]) (name: "${package}/${name}");
          settings.message-logger = {
            ignoreBots = true;
            ignoreSelf = true;
          };
        };
      }
      ''
        mkdir -p "$out"
        tar -xzf ${catalog} -C "$out" --strip-components=1 ${
          lib.strings.escapeShellArgs (map (file: "plugins/${file}") files)
        }
        ln -s ${theme} "$out/${themeFile}"
      '';
in
package
