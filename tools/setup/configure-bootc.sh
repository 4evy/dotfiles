#!/usr/bin/env bash
# shellcheck shell=bash
set -euo pipefail

profile=$1
farstep=$(nix build "$PWD#farstep-with-sky" --no-link --print-out-paths)
nix_env=$(command -v nix-env) || {
	echo 'Nix is missing nix-env' >&2
	exit 1
}
sudo "$nix_env" --profile "$profile" --set "$farstep"
sudo ln --symbolic --force --no-dereference "$profile/bin/farstep-desktop" /usr/local/bin/farstep-desktop

user=$(id -un)
sudo usermod --append --groups input,uinput "$user"
sudo usermod --shell /bin/zsh "$user"
sudo modprobe uinput
if [[ ${DOTFILES_KEEP_INPUT_REMAPPER-} != 1 ]] && systemctl cat input-remapper.service >/dev/null 2>&1; then
	sudo systemctl mask --now input-remapper.service
fi
sudo systemctl start kanata-main.service
