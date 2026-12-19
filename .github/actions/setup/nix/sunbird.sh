#!/usr/bin/env bash
# shellcheck shell=bash
set -euo pipefail

# The bundle copies the patched library and selected plugins. Neither builder
# is in the runtime closure, but both can be reused across plugin edits
check=$(nix path-info --derivation "$1")
bundle=$(nix-store -qR "$check" | grep -E -- '-sunbird-.*-with-plugins\.drv$')
inputs=$(nix-store -q --references "$bundle")
runtime=$(grep -E -- '-sunbird-[0-9].*\.drv$' <<<"$inputs")
plugins=$(grep -E -- '-sunbird-site-plugins-.*\.drv$' <<<"$inputs")
nix-store -q --outputs "$runtime" "$plugins" >"$RUNNER_TEMP/sunbird-outputs"

# Use the fixed-output hashes from the actual Nixcord derivations. Avoid the
# github.com download redirects that stalled both fetchers on hosted runners
prefetch() {
	local drv=$1 pattern=$2 path name info hash url
	path=$(nix-store -q --outputs "$drv")
	name=${path##*/}
	if [[ -e $path || -f $RUNNER_TEMP/nix-build-cache/${name%%-*}.narinfo ]]; then
		return
	fi
	drv=$(nix-store -q --references "$drv" | grep -E -- "$pattern")
	info=$(nix derivation show "$drv" | jq -er '.derivations[] | [.outputs.out.hash, .structuredAttrs.urls[0]] | @tsv')
	IFS=$'\t' read -r hash url <<<"$info"
	case $url in
		https://github.com/sunbird-tools/sunbird/archive/*.tar.gz)
			local rev=${url##*/}
			nix store prefetch-file --unpack --name source --expected-hash "$hash" \
				"https://codeload.github.com/sunbird-tools/sunbird/tar.gz/${rev%.tar.gz}"
			;;
		https://github.com/sunbird-tools/sunbird/releases/download/*/site.tar.gz)
			local release=${url%/*}
			gh release download "${release##*/}" -R sunbird-tools/sunbird \
				-p site.tar.gz -D "$RUNNER_TEMP"
			nix store prefetch-file --expected-hash "$hash" "file://$RUNNER_TEMP/site.tar.gz"
			;;
		*)
			echo "Unsupported Sunbird input: $url" >&2
			exit 1
			;;
	esac
}

prefetch "$plugins" '-site\.tar\.gz\.drv$' &
site=$!
prefetch "$runtime" '-source\.drv$'
wait "$site"
