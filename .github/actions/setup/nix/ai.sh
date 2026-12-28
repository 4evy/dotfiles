#!/usr/bin/env bash
# shellcheck shell=bash
set -euo pipefail

# Fetch only this check's release assets, not other platforms or tools
url=$(nix eval --raw .#lib.aiCache.url)
tag=${url##*/}
work=$(mktemp -d "$RUNNER_TEMP/ai.XXXXXXXX")
trap 'rm -rf "$work"' EXIT

# Runtime references include source files as well as derivation outputs
nix path-info --derivation "$@" | xargs nix-store -qR >"$work/paths"
grep '\.drv$' "$work/paths" | xargs nix-store -q --outputs |
	awk -F/ '{print substr($NF, 1, 32)}' "$work/paths" - >"$work/hashes"
gh api "repos/4evy/ai/releases/tags/$tag" --jq '.assets[].name' >"$work/assets"
awk 'NR == FNR { hashes[$1 ".narinfo"]; next } $1 in hashes' \
	"$work/hashes" "$work/assets" >"$work/infos"

# gh downloads through the releases API rather than github.com browser URLs
mirror=$work/ai-cache
mkdir "$mirror"
download() {
	local args=() file
	for file in "$@"; do args+=(-p "$file"); done
	gh release download "$tag" -R 4evy/ai -D "$mirror" "${args[@]}"
	for file in "$@"; do
		[[ -s $mirror/$file ]] || {
			printf 'Missing cache asset: %s\n' "$file" >&2
			return 1
		}
	done
}
# Darwin's bootstrap Bash predates mapfile
infos=()
while IFS= read -r file; do infos+=("$file"); done <"$work/infos"
((${#infos[@]}))
download nix-cache-info "${infos[@]}"
awk '/^URL: / { print $2 }' "$mirror"/*.narinfo | sort -u >"$work/nars"
nars=()
while IFS= read -r file; do nars+=("$file"); done <"$work/nars"
((${#nars[@]}))
for file in "${nars[@]}"; do
	[[ $file =~ ^[0-9a-z]{52}\.nar\.zst$ ]] || {
		printf 'Invalid NAR name: %s\n' "$file" >&2
		exit 1
	}
done
download "${nars[@]}"

# Keep the release separate from the trusted local build cache. Nix checks
# its signatures against the pinned keys when substituting from this directory
mv -f -- "$mirror" "$RUNNER_TEMP/"
