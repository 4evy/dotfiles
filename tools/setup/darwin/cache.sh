#!/bin/bash
# shellcheck shell=bash
set -euo pipefail

if (($#)); then
	printf 'Usage: %s\n' "$0" >&2
	exit 2
fi
# Select realized outputs, never a package from a newer checkout
nix=/run/current-system/sw/bin/nix
cache=/var/db/dotfiles-darwin-cache
keys=/var/root/.dotfiles-nix-cache
roots=()
closure=$("$nix" path-info -r /run/current-system)
while IFS= read -r path; do
	name=${path#/nix/store/*-}
	if [[ $name =~ ^(ghidra-native|ghidra-bsim-lshvector|z3|jujutsu|jj-patched|kanata|tweezle)-[0-9] ]]; then
		roots+=("$path")
	fi
done <<<"$closure"
if ((${#roots[@]} == 0)); then
	echo 'No native tool outputs in the active system' >&2
	exit 1
fi

# Never let an unprivileged cache writer sign arbitrary daemon substitutes
sudo /usr/bin/install -d -o root -g wheel -m 0755 "$cache"
sudo /usr/bin/install -d -o root -g wheel -m 0700 "$keys"
sudo /bin/sh -eu -c '
  umask 077
  if [ ! -f "$2/signing-key" ]; then
    new=$(/usr/bin/mktemp "$2/key.XXXXXX")
    trap '\''rm -f "$new"'\'' EXIT
    "$1" key generate-secret --key-name dotfiles-darwin-1 > "$new"
    ln "$new" "$2/signing-key" || test -f "$2/signing-key"
  fi
' _ "$nix" "$keys"
url=file://$cache
public=$(sudo /bin/sh -ec 'exec "$1" key convert-secret-to-public < "$2/signing-key"' _ "$nix" "$keys")
# Replace only generated cache files after verifying the new generation
stage=$(sudo /usr/bin/mktemp -d "$cache/stage.XXXXXX")
trap 'sudo /usr/bin/find "$stage" -depth -delete' EXIT
sudo "$nix" copy --to "file://$stage?compression=zstd&secret-key=$keys/signing-key" "${roots[@]}"
sudo "$nix" store verify --store "file://$stage" --trusted-public-keys "$public" --sigs-needed 1 "${roots[@]}"
sudo /usr/bin/rsync -r --delete-after --include='/nar/' --include='/nar/*.nar.zst' \
	--include='/*.narinfo' --include='/nix-cache-info' --exclude='*' "$stage/" "$cache/"

# Install trust only after Nix validates the cached NARs and signatures
printf 'extra-substituters = %s\nextra-trusted-public-keys = %s\n' "$url" "$public" |
	sudo /bin/sh -eu -c '
    tmp=$(/usr/bin/mktemp "$1/client.XXXXXX")
    trap '\''rm -f "$tmp"'\'' EXIT
    cat > "$tmp"
    chmod 0644 "$tmp"
    mv -f "$tmp" "$1/client.conf"
  ' _ "$cache"
