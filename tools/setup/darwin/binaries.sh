#!/bin/bash
# shellcheck shell=bash
set -euo pipefail

if [[ $# != 1 || ($1 != pack && $1 != restore) ]]; then
	printf 'Usage: %s pack|restore\n' "$0" >&2
	exit 2
fi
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

download() {
	local repo=4evy/dotfiles
	gh run download --repo "$repo" --name "$name" --dir "$work" || return 1
	# Only trust packages attested by our own workflow on the default branch
	gh attestation verify "$work/$name.gz" --repo "$repo" --source-ref refs/heads/master \
		--signer-workflow "$repo/.github/workflows/darwin-binaries.yaml" \
		--deny-self-hosted-runners
}

case $1 in
	pack)
		printf 'name=%s\n' "$name" >>"$GITHUB_OUTPUT"
		# Refresh retention without recompiling or claiming a new build
		if [[ ${GITHUB_EVENT_NAME-} == push ]] && download; then
			mv "$work/$name.gz" "$RUNNER_TEMP/"
			echo 'reused=true' >>"$GITHUB_OUTPUT"
			exit 0
		fi
		nix build --out-link "$work/result" "${targets[@]}"
		# Include the runtime libraries so the archive works on a clean store
		closure=$(nix-store --query --requisites "${paths[@]}")
		outputs=()
		while read -r output; do outputs+=("$output"); done <<<"$closure"
		nix-store --export "${outputs[@]}" | gzip -1 >"$RUNNER_TEMP/$name.gz"
		;;
	restore)
		((missing)) || exit 0
		download
		gzip -dc "$work/$name.gz" | sudo /run/current-system/sw/bin/nix-store --import >/dev/null
		nix path-info "${paths[@]}"
		;;
esac
