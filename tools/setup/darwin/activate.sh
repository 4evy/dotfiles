#!/bin/bash
# shellcheck shell=bash
set -euo pipefail

if (($#)); then
	printf 'Usage: %s\n' "$0" >&2
	exit 2
fi
darwin_source=$(nix eval --impure --raw --expr '(builtins.fromTOML (builtins.readFile ./.tack/pins.toml)).inputs.darwin.url')
# Git pins track commits, path pins expose the live working tree
case $darwin_source in
	git+file:* | path:*) nix run .#tack -- update darwin ;;
esac
build_root=$(mktemp -d)
trap 'rm -rf "$build_root"' EXIT

# The running daemon doesn't know the next generation's signing keys yet
# Pass output paths so a substitute miss can't trigger a source build as root
cache=$(nix eval --raw .#lib.aiCache --apply 'c: c.url + " " + builtins.concatStringsSep " " c.keys')
read -r url keys <<<"$cache"
ai=$(nix eval --raw .#ai-tools.outPath)
farstep=$(nix eval --raw .#farstep.outPath)
substitute_ai() {
	sudo -H /nix/var/nix/profiles/default/bin/nix build --no-link \
		--extra-substituters "$1" --extra-trusted-public-keys "$keys" \
		"$ai" "$farstep"
}
if ! substitute_ai "$url"; then
	# GitHub's download URLs can miss assets still available through the API
	command -v gh >/dev/null || exit 1
	echo 'Fetching signed AI binaries through the GitHub API.' >&2
	RUNNER_TEMP="$build_root" just nix ci prefetch ai-tools farstep
	# Nix parses substituters as a whitespace-separated list of store URLs
	cache_path=$(printf '%s' "$build_root/ai-cache" |
		/usr/bin/perl -pe 's{[^A-Za-z0-9._~/-]}{sprintf "%%%02X", ord($&)}ge')
	substitute_ai "file://$cache_path"
fi
# Bootstrap only until the daemon has the release key. As above, pass paths
# rather than derivations so that misses build as the user below
cache=$(jq -er '.[] | select(.key | startswith("dotfiles-")) | [.url, .key] | @tsv' data/nix/caches.json)
read -r url key <<<"$cache"
if [[ " $(nix config show trusted-public-keys) " != *" $key "* ]]; then
	outputs=$(nix eval --raw .#lib.cachePackages.aarch64-darwin --apply '
	  packages: builtins.concatStringsSep "\n" (map toString (builtins.attrValues packages))')
	missing=()
	while read -r path; do
		[[ -e $path ]] || missing+=("$path")
	done <<<"$outputs"
	if ((${#missing[@]})); then
		sudo -H /nix/var/nix/profiles/default/bin/nix build --no-link --keep-going \
			--extra-substituters "$url" --extra-trusted-public-keys "$key" "${missing[@]}" ||
			echo 'Some cache entries unavailable, continuing with Nix.' >&2
	fi
fi
# Use upstream nh for build progress and keep the result rooted for ndw
build_args=(--out-link "$build_root/system" --hostname evy)
# Tack resolves external path pins outside the flake's store snapshot
if [[ $darwin_source == path:* ]]; then
	build_args+=(--impure)
fi
nix shell .#nh --command nh darwin build "${build_args[@]}" .
system=$(readlink "$build_root/system")

brew_mode=no-upgrade
if [[ ${DOTFILES_HOMEBREW_UPGRADE-} == 1 ]]; then
	brew_mode=upgrade
fi
# ndw clears the environment at its shebang, but preserves open descriptors
sudo --preserve-env=DOTFILES_SUDO_PASSWORD,SUDO_ASKPASS /bin/bash -p -c '
	brew_mode=$1
	shift
	exec /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin "$@" 8< <(
		printf "%s\n" dotfiles-homebrew-v1 "$brew_mode"
		printf "%s\0" "${SUDO_ASKPASS-}" "${DOTFILES_SUDO_PASSWORD-}"
	)
' dotfiles-activate "$brew_mode" "$system/sw/bin/darwin" switch --store-path "$system"
