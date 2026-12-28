#!/usr/bin/env bash
# shellcheck shell=bash
set -euo pipefail

if (($#)); then
	printf 'Usage: %s\n' "$0" >&2
	exit 1
fi

CDPATH='' cd -P -- "$(dirname -- "$0")/../../.."
recipes=systems/spectrum/recipes
base=$(yq -er '."base-image" + ":" + ."image-version"' "$recipes/spectrum.yml")
# CI verifies this exact tag and digest before BlueBuild resolves the image
if [[ ! $base =~ ^[a-z0-9.-]+(:[0-9]+)?(/[a-z0-9._-]+)+:[a-zA-Z0-9_][a-zA-Z0-9_.-]{0,127}@sha256:[a-f0-9]{64}$ ]]; then
	echo 'Expected a digest-pinned Spectrum base image' >&2
	exit 1
fi

# --write-to needs a fresh path and can leave partial output on failure
staging=$(mktemp -d)
trap 'rm -rf -- "$staging"' EXIT
nix eval .#lib.spectrumBuildData.sources --write-to "$staging/sources"
cp -R -- "$staging/sources" "$recipes/"
printf '%s\n' "$base"
