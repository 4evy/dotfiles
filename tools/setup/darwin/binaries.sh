#!/bin/bash
set -euo pipefail

# The derivation outputs include the package set, source pins and patch options
tools=$(nix eval --raw .#lib.darwinBinaries --apply '
  tools: builtins.concatStringsSep "\n" (builtins.attrValues
    (builtins.mapAttrs (name: package: name + " " + toString package) tools))
')
key=$(printf '%s\n' "$tools" | shasum -a 256 | cut -d' ' -f1)
name=darwin-tools-$key
work=$(mktemp -d)
trap 'rm -r -- "$work"' EXIT
targets=()
paths=()
missing=0
while read -r attr path; do
	targets+=(".#lib.darwinBinaries.$attr")
	paths+=("$path")
	[[ -d $path ]] || missing=1
done <<<"$tools"

case ${1-} in
	pack)
		nix build --out-link "$work/result" "${targets[@]}"
		# Include the runtime libraries so the archive works on a clean store
		closure=$(nix-store --query --requisites "${paths[@]}")
		outputs=()
		while read -r output; do outputs+=("$output"); done <<<"$closure"
		nix-store --export "${outputs[@]}" | gzip -1 >"$RUNNER_TEMP/$name.gz"
		printf 'name=%s\n' "$name" >>"$GITHUB_OUTPUT"
		;;
	restore)
		((missing)) || exit 0
		repo=4evy/dotfiles
		gh run download --repo "$repo" --name "$name" --dir "$work"
		archive="$work/$name.gz"
		# Only trust packages attested by our own workflow on the default branch
		gh attestation verify "$archive" --repo "$repo" --source-ref refs/heads/master \
			--signer-workflow "$repo/.github/workflows/darwin-binaries.yaml" \
			--deny-self-hosted-runners
		gzip -dc "$archive" | sudo /run/current-system/sw/bin/nix-store --import >/dev/null
		nix path-info "${paths[@]}"
		;;
	*)
		echo "Usage: $0 pack|restore" >&2
		exit 2
		;;
esac
