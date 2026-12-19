#!/usr/bin/env bash
# shellcheck shell=bash
set -euo pipefail

configuration=/etc/nix/nix.custom.conf
[[ $OSTYPE == linux* && ! -e /etc/NIXOS && -f $configuration ]] || exit 0
IFS= read -r header <"$configuration" || exit 0
case $header in
	'# Managed by the dotfiles Ansible tools role.' | '# Spectrum overrides for the installer-managed Determinate Nix daemon') ;;
	*) exit 0 ;;
esac

# Reuse the image's cache selection, including the locked release keys
cd -- "$(dirname -- "$0")/../.."
temporary=$(mktemp -d)
trap 'rm -rf "$temporary"' EXIT
updated=$temporary/nix.custom.conf
cache_line='^[[:space:]]*extra-(substituters|trusted-public-keys)[[:space:]]*='
{
	sed -Ez 's/[[:space:]]*$/\n/' "$configuration" | sed -E "/$cache_line/d"
	nix eval --raw .#lib.spectrumBuildData.config.nixCustomConf | grep -E "$cache_line"
} >"$updated"
if ! cmp -s "$updated" "$configuration"; then
	sudo install -m 0644 -o root -g root "$updated" "$configuration"
	sudo systemctl restart nix-daemon.service
	echo 'Updated dotfiles-owned Nix binary caches'
fi
