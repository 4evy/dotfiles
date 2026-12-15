{ lib, aiCache }:
let
  cacheSettings = import ./cache.nix {
    inherit lib aiCache;
    platform = "spectrum";
  };
  defaults = import ./gnome/defaults.nix { inherit lib; };
in
{
  nixCustomConf = ''
    # Spectrum overrides for the installer-managed Determinate Nix daemon
  ''
  + lib.generators.toKeyValue { mkKeyValue = lib.generators.mkKeyValueDefault { } " = "; } {
    builders-use-substitutes = true;
    extra-experimental-features = "parallel-eval";
    extra-substituters = lib.strings.concatStringsSep " " cacheSettings.extra-substituters;
    extra-trusted-public-keys = lib.strings.concatStringsSep " " cacheSettings.extra-trusted-public-keys;
  };
  dconf = lib.generators.toDconfINI (
    lib.attrsets.recursiveUpdate defaults { "org/gnome/mutter".overlay-key = "Super_L"; }
  );
}
