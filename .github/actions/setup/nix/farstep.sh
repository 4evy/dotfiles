#!/usr/bin/env bash
set -euo pipefail

# Match release assets to this check's derivations before fetching any NARs.
# The release also contains other platforms and the entire Ghidra toolchain
url=$(nix eval --raw .#lib.aiCache.url)
tag=${url##*/}
work=$(mktemp -d "$RUNNER_TEMP/farstep.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
# A prefix restore may belong to a different release. Never use that mirror
# if fetching the current one fails
if [[ -d $RUNNER_TEMP/ai-cache ]]; then mv "$RUNNER_TEMP/ai-cache" "$work/old"; fi
nix path-info --derivation "$@" | xargs nix-store -qR | grep '\.drv$' |
	xargs nix-store -q --outputs | awk -F/ '{print substr($NF, 1, 32)}' >"$work/hashes"
gh api "repos/4evy/ai/releases/tags/$tag" --jq '.assets[].name' >"$work/assets"
awk 'NR == FNR { hashes[$1 ".narinfo"]; next } $1 in hashes' \
	"$work/hashes" "$work/assets" >"$work/infos"

# gh downloads through the releases API rather than github.com browser URLs
mirror=$work/cache
mkdir "$mirror"
download() {
	local args=() file
	for file in "$@"; do args+=(-p "$file"); done
	gh release download "$tag" -R 4evy/ai -D "$mirror" "${args[@]}"
}
mapfile -t infos <"$work/infos"
((${#infos[@]}))
download nix-cache-info "${infos[@]}"
awk '/^URL: / { print $2 }' "$mirror"/*.narinfo | sort -u >"$work/nars"
mapfile -t nars <"$work/nars"
((${#nars[@]}))
for file in "${nars[@]}"; do [[ $file =~ ^[0-9a-z]{52}\.nar\.zst$ ]]; done
download "${nars[@]}"
for file in "${infos[@]}" "${nars[@]}"; do [[ -s $mirror/$file ]]; done

# Keep the release separate from the trusted local build cache. Nix checks
# its signatures against the pinned keys when substituting from this directory
mv "$mirror" "$RUNNER_TEMP/ai-cache"
