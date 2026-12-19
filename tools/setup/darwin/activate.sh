#!/bin/bash
# shellcheck shell=bash
set -euo pipefail

darwin_source=$(nix eval --impure --raw --expr '(builtins.fromTOML (builtins.readFile ./.tack/pins.toml)).inputs.darwin.url')
# Git pins track commits, path pins expose the live working tree
case $darwin_source in
	git+file:* | path:*) nix run .#tack -- update darwin ;;
esac
# The running daemon doesn't know the next generation's signing keys yet
# Evaluate as the user and let root only substitute the two locked outputs
cache=$(nix eval --raw .#lib.aiCache --apply 'c: c.url + " " + builtins.concatStringsSep " " c.keys')
read -r url keys <<<"$cache"
ai=$(nix eval --raw .#ai-tools.drvPath)
farstep=$(nix eval --raw .#farstep.drvPath)
sudo /nix/var/nix/profiles/default/bin/nix build --no-link --max-jobs 0 --builders '' \
	--extra-substituters "$url" --extra-trusted-public-keys "$keys" \
	"$ai^out" "$farstep^out"
# Fresh installs may not have GitHub CLI or a matching archive yet
if command -v gh >/dev/null && ! tools/setup/darwin/binaries.sh restore; then
	echo 'No verified Darwin archive available, continuing with Nix.' >&2
fi
# Keep the candidate rooted until its own ndw wrapper takes over
build_root=$(mktemp -d)
trap 'rm -rf "$build_root"' EXIT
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
