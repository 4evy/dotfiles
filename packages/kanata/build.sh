#!/usr/bin/env bash
# shellcheck shell=bash

set -euo pipefail

source_lock=${SOURCE_LOCK:?SOURCE_LOCK must point to the generated source lock}
prefix=${PREFIX:-/out/usr}
source_directory=${SOURCE_DIRECTORY:-/build/kanata-source}

source_repository=$(jq -er '.repository' "$source_lock")
source_revision=$(jq -er '.revision' "$source_lock")
install -d -m 0755 "$source_directory"
git init -q "$source_directory"
git -C "$source_directory" remote add origin "$source_repository"
git -C "$source_directory" fetch --depth=1 origin "$source_revision"
git -C "$source_directory" checkout --detach --quiet FETCH_HEAD

cargo build \
	--manifest-path "$source_directory/Cargo.toml" \
	--locked \
	--release \
	--bin kanata
install -D -m 0755 "$source_directory/target/release/kanata" "$prefix/bin/kanata"
"$prefix/bin/kanata" --version
