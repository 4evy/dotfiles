# Normalize the TOML source inventory before rendering runtime JSON
{ lib }:
let
  inventory = lib.trivial.importTOML ./manifest.toml;
in
inventory
// {
  files = lib.lists.map (
    entry:
    if builtins.isString entry then
      {
        source = entry;
        target = entry;
      }
    else
      { target = entry.source; } // entry
  ) inventory.files;
}
