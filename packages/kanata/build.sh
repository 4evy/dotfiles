#!/usr/bin/env bash
# shellcheck shell=bash

set -euo pipefail

source_lock=${SOURCE_LOCK:?SOURCE_LOCK must point to the generated source lock}
patch_stack=${PATCH_STACK:-kanata}
prefix=${PREFIX:-/out/usr}
source_directory=${SOURCE_DIRECTORY:-/build/kanata-source}

source_repository=$(jq -er '.kanata.repository' "$source_lock")
source_revision=$(jq -er '.kanata.revision' "$source_lock")
install -d -m 0755 "$source_directory"
git init -q "$source_directory"
git -C "$source_directory" remote add origin "$source_repository"
git -C "$source_directory" fetch --depth=1 origin "$source_revision"
git -C "$source_directory" checkout --detach --quiet FETCH_HEAD

patches_repository=$(jq -er '.patches.repository' "$source_lock")
patches_revision=$(jq -er '.patches.revision' "$source_lock")
git init -q /build/patches
git -C /build/patches remote add origin "$patches_repository"
git -C /build/patches fetch --depth=1 origin "$patches_revision"
git -C /build/patches checkout --detach --quiet FETCH_HEAD
patches="/build/patches/stacks/$patch_stack/patches"
test -s "$patches/series"

while IFS= read -r patch_name || [[ -n $patch_name ]]; do
	[[ -n $patch_name ]] || continue
	git -C "$source_directory" apply "$patches/$patch_name"
done <"$patches/series"

cargo build \
	--manifest-path "$source_directory/Cargo.toml" \
	--locked \
	--release \
	--features cmd \
	--bin kanata
install -D -m 0755 "$source_directory/target/release/kanata" "$prefix/bin/kanata"
"$prefix/bin/kanata" --version
