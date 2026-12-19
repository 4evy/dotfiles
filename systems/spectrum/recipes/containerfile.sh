#!/usr/bin/env bash
# shellcheck shell=bash
set -euo pipefail

# Skopeo and the generated FROM use a digest without the recipe's tag
tagged=${1%@*}
base="${tagged%:*}@${1##*@}"
version=$(skopeo inspect --config "docker://$base" |
	jq -er '.config.Labels["org.opencontainers.image.version"] | capture("^(?<major>[0-9]+)\\.").major')
printf 'version=%s\n' "$version" >>"$GITHUB_OUTPUT"

generated="$RUNNER_TEMP/Containerfile.bluebuild"
bluebuild generate --build-driver docker --run-driver docker \
	--output "$generated" recipes/spectrum.yml
IFS= read -r first <"$generated"
if [[ $first != "ARG BASE_IMAGE=\"$base\"" ]]; then
	echo "Expected the verified base $base, got $first" >&2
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
' "$generated" >"$RUNNER_TEMP/Containerfile"
