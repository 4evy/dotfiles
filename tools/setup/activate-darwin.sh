#!/bin/bash
set -euo pipefail

darwin_source=$(nix eval --impure --raw --expr '(import ./flake.nix).inputs.darwin.url')
# Refresh local working trees after edits change their recorded NAR hash
case $darwin_source in
	git+file:* | path:*) nix flake update darwin --allow-dirty-locks ;;
esac
system=$(nix build '.#darwin.configurations.evy.system' --no-link --print-out-paths)

brew_mode=no-upgrade
if [[ ${DOTFILES_HOMEBREW_UPGRADE-} == 1 ]]; then
	brew_mode=upgrade
fi
# ndw clears the environment at its shebang, but preserves open descriptors
exec sudo --preserve-env=DOTFILES_SUDO_PASSWORD,SUDO_ASKPASS /bin/bash -p -c '
	brew_mode=$1
	shift
	exec "$@" 8< <(
		printf "%s\n" dotfiles-homebrew-v1 "$brew_mode"
		printf "%s\0" "${SUDO_ASKPASS-}" "${DOTFILES_SUDO_PASSWORD-}"
	)
' dotfiles-activate "$brew_mode" "$system/activate" --profile /nix/var/nix/profiles/system
