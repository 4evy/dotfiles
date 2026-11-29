{ lib, parseRules }:
let
  /**
    Uppercase only the initial character, preserving camel-case suffixes

    # Type
    `capitalize :: String -> String`

    # Examples
    `capitalize "callTimer"` returns `"CallTimer"`
  */
  capitalize =
    name: lib.strings.toUpper (lib.strings.substring 0 1 name) + lib.strings.substring 1 (-1) name;

  /**
    Map a Nixcord plugin name to Equicord's JSON key, honoring rename rules

    # Type
    `pluginJsonName :: String -> String`

    # Examples
    Without an explicit rule, `pluginJsonName "callTimer"` returns `"CallTimer"`
  */
  pluginJsonName = name: parseRules.pluginRenames.${name} or (capitalize name);

  /**
    Convert `enable` into `enabled`, which defaults to `true` when omitted

    # Type
    `pluginToJson :: AttrSet -> AttrSet`

    # Examples
    `pluginToJson { enable = false; }` returns `{ enabled = false; }`
  */
  pluginToJson =
    plugin:
    (lib.attrsets.removeAttrs plugin [ "enable" ])
    // {
      enabled = plugin.enable or true;
    };

  policy = lib.trivial.importJSON ./plugins.json;
  nixcordConfig = {
    inherit (policy) useQuickCss;
    plugins =
      lib.attrsets.genAttrs policy.enabled (_: {
        enable = true;
      })
      // policy.configured;
  };

  jsonConfig = nixcordConfig // {
    plugins = lib.attrsets.mapAttrs' (
      name: plugin: lib.attrsets.nameValuePair (pluginJsonName name) (pluginToJson plugin)
    ) nixcordConfig.plugins;
  };
in
{
  inherit
    jsonConfig
    nixcordConfig
    ;
}
