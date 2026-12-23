{ lib, inputs }:
let
  cacheSettings = import ./cache.nix {
    inherit lib;
    aiCache = inputs.ai.lib.binaryCache;
    platform = "spectrum";
  };
  defaults = import ./gnome/defaults.nix { inherit lib; };
  kanata = inputs._meta.source-kanata;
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
in
{
  config = { inherit nixCustomConf dconf; };
  # nix eval --write-to mirrors this tree into the BlueBuild context
  sources = {
    system.etc.nix."nix.custom.conf" = nixCustomConf;
    system.etc.dconf.db."local.d"."60-spectrum-workstation" = dconf;
    "kanata.json" = lib.strings.toJSON {
      repository = "https://github.com/${kanata.owner}/${kanata.repo}.git";
      revision = kanata.rev;
    };
  };
}
