import '../module.just'
import 'system.just'

set default-list

[private]
repository_checks := ["pre-commit", "treefmt"]

# Evaluate the system configuration before the flake's import-from-derivation
# checks, then build the repository lint and formatting checks.
[group('check')]
check: _eval-system
    nix flake check --keep-going --no-build
    {{ just_command }} nix checks build {{ quote(repository_checks) }}

_eval-system:
    nix eval --raw .#nixosConfigurations.nixos.config.system.build.toplevel.drvPath >/dev/null

# Query output paths from the derivations without building or probing substitutes
[group('check')]
cache-key *names=repository_checks:
    nix path-info --derivation {{ quote('.#checks.' + nix_system + '.' + names) }} | \
      xargs nix-store --query --outputs | LC_ALL=C sort -u | sha256sum | cut -d' ' -f1

# Fetch GitHub inputs through the API before handing the build to Nix
[group('check')]
prefetch +names:
    bash .github/actions/setup/nix/{{ if names == ['sunbird-plugins'] { 'sunbird' } else { 'farstep' } }}.sh \
      {{ quote('.#checks.' + nix_system + '.' + names) }}

# Cache the native outputs and their runtime dependencies, not build-only
# vendor trees. Repository evaluation also needs intermediate IFD outputs
[group('check')]
cache *names:
    cache="$RUNNER_TEMP/nix-build-cache"
    next=$(mktemp -d "$RUNNER_TEMP/nix-build-cache.XXXXXX")
    trap 'rm -rf "$next"' EXIT
    scope=({{ quote(if names == [] { ['--all'] } else { ['--recursive', '.#checks.' + nix_system + '.' + names] }) }})
    if [[ -f $RUNNER_TEMP/sunbird-outputs ]]; then
      while read -r output; do
        if [[ -e $output ]]; then scope+=("$output"); fi
      done <"$RUNNER_TEMP/sunbird-outputs"
    fi
    nix path-info --json --json-format 1 "${scope[@]}" >"$RUNNER_TEMP/nix-build-paths.json"
    jq -r 'to_entries[] | select(.value.deriver != null and (.value.signatures | length) == 0) | .key' \
      "$RUNNER_TEMP/nix-build-paths.json" | \
      nix copy --to "file://$next?compression=zstd" --stdin
    # Nix requires complete references while exporting. Drop signed paths only
    # after the copy, then retain blobs referenced by the remaining narinfos
    jq -j --arg directory "$next" '
      to_entries[] | select((.value.signatures | length) > 0) |
      "\($directory)/\(.key | split("/")[-1][:32]).narinfo\u0000"
    ' "$RUNNER_TEMP/nix-build-paths.json" | xargs -0 rm -f --
    declare -A retained=()
    for info in "$next"/*.narinfo; do
      [[ -f "$info" ]] || continue
      while read -r field value; do
        if [[ "$field" == URL: ]]; then retained["$value"]=1; fi
      done <"$info"
    done
    for nar in "$next"/nar/*; do
      [[ -f "$nar" ]] || continue
      [[ -n ${retained["nar/${nar##*/}"]+present} ]] || rm "$nar"
    done
    # Unused outputs from the restored archive never entered this store
    rm -rf "$cache"
    mv "$next" "$cache"
