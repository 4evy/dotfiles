#!/usr/bin/env bash
# shellcheck shell=bash
set -euo pipefail

pinned='^([^[:space:]@]+/[^[:space:]@/:]+):[^[:space:]@/:]+@(sha256:[a-f0-9]{64})$'
if [[ $# != 1 || ! $1 =~ $pinned ]]; then
	printf 'Usage: %s BASE_IMAGE:TAG@sha256:DIGEST\n' "$0" >&2
	exit 1
fi
: "${RUNNER_TEMP:?}" "${GITHUB_OUTPUT:?}"

# Skopeo and the generated FROM use a digest without the recipe's tag
base="${BASH_REMATCH[1]}@${BASH_REMATCH[2]}"
version=$(skopeo inspect --config "docker://$base" |
	jq -er '.config.Labels["org.opencontainers.image.version"] | capture("^(?<major>[0-9]+)\\.").major')

staging=$(mktemp -d -- "$RUNNER_TEMP/spectrum.XXXXXXXX")
trap 'rm -rf -- "$staging"' EXIT
if [[ $staging != /* ]]; then
	staging=$PWD/$staging
fi
generated="$staging/Containerfile.bluebuild"
(
	CDPATH='' cd -P -- "$(dirname -- "$0")/../../.."
	bluebuild generate --build-driver docker --run-driver docker \
		--output "$generated" recipes/spectrum.yml
)
if ! IFS= read -r first <"$generated" || [[ $first != "ARG BASE_IMAGE=\"$base\"" ]]; then
	printf 'Expected the verified base %s, got %s\n' "$base" "${first-}" >&2
	exit 1
fi

# BlueBuild appends a cleanup RUN after every module. Keep the linked /usr
# payload last so BuildKit can reuse all Bluefin layers without unpacking them
awk '
	$0 == "COPY --from=spectrum-apps --link /out/usr /usr" { copy = $0; count++; next }
	{ print }
	END {
		if (count != 1) {
			print "Expected one linked Spectrum application layer" > "/dev/stderr"
			exit 1
		}
		print copy
	}
' "$generated" >"$staging/Containerfile"
mv -fT -- "$staging/Containerfile" "$RUNNER_TEMP/Containerfile"
printf 'version=%s\n' "$version" >>"$GITHUB_OUTPUT"
