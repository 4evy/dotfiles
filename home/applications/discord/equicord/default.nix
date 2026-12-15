{ inputs, lib }:
let
  inherit
    (import ../../../theme/palette {
      inherit inputs lib;
    })
    palette
    ;
  quickCss = import ./theme.nix {
    inherit lib palette;
    exceptions = lib.trivial.readFile ./exceptions.css;
  };
  policy = lib.trivial.importJSON ./plugins.json;
in
{
  inherit quickCss;
  config = {
    inherit (policy) useQuickCss;
    plugins =
      lib.attrsets.genAttrs policy.enabled (_: {
        enable = true;
      })
      // policy.configured;
  };
}
