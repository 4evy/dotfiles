{ lib, inputs }:
let
  cacheSettings = import ./cache.nix {
    inherit lib;
    aiCache = inputs.ai.lib.binaryCache;
    platform = "spectrum";
  };
  defaults = import ./gnome/defaults.nix { inherit lib; };
  inherit (inputs.patches.stackSources) kanata;
  inherit (inputs._meta) patches;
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
    "kanata.json" =
      assert patches.type == "github";
      assert builtins.match "https://github[.]com/[^/]+/[^/]+" kanata.canonical != null;
      lib.strings.toJSON {
        kanata = {
          repository = "${lib.strings.removeSuffix ".git" kanata.canonical}.git";
          inherit (kanata) revision;
        };
        patches = {
          repository = "https://github.com/${patches.owner}/${patches.repo}.git";
          revision = patches.rev;
        };
      };
  };
}
