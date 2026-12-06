import '../module.just'
import 'system.just'

set default-list
# Build all named flake checks, even if an independent target fails
[group('check')]
build +names:
    nix build --no-link --keep-going --print-build-logs {{ quote('.#checks.' + nix_system + '.' + names) }}

# Exclude the complete OS build and the repository checks run separately in CI
# Discover names without forcing package derivations or keeping a list in YAML
[group('check')]
list:
    nix eval --raw .#lib.checkNames.{{ nix_system }} --apply \
      'names: builtins.toJSON (builtins.filter (name: !(builtins.elem name ["pre-commit" "treefmt" "nixos"])) names) + "\n"'

# Share the workstation store with the two checks that build the same bundles
[group('check')]
groups:
    {{ just_command }} --quiet nix checks list | jq -c '
      group_by(if IN("dotfiles-workstation", "hyper-window-tiling", "theme-run")
               then "dotfiles-workstation" else . end) | map(join(" "))'
