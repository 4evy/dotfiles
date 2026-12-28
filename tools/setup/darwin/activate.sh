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
# Fresh installs may not have GitHub CLI or a matching archive yet
if command -v gh >/dev/null && ! tools/setup/darwin/binaries.sh restore; then
	echo 'No verified Darwin archive available, continuing with Nix.' >&2
fi
# Keep the candidate rooted until its own ndw wrapper takes over
build_args=(--out-link "$build_root/system" --print-out-paths)
# Tack resolves external path pins outside the flake's store snapshot
if [[ $darwin_source == path:* ]]; then
	build_args+=(--impure)
fi
system=$(nix build '.#darwin.configurations.evy.system' "${build_args[@]}")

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
' dotfiles-activate "$brew_mode" "$system/sw/bin/nh" darwin switch --store-path "$system"
