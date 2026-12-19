#!/usr/bin/env bash
# shellcheck shell=bash
set -euo pipefail
[[ $OSTYPE == linux* ]] || exit 0

desktop=$(dirname -- "$0")/../workstation/assets/linux/desktop.gjs
if installed=$(gnome-extensions list --system 2>/dev/null); then
	wanted=(focused-window-dbus@flexagoon.com hyper-window-tiling@4evy.local)
	if [[ ! -e /etc/NIXOS ]]; then
		wanted+=(window-calls-extended@hseliger.eu xremap@k0kubun.com)
	fi
	for extension in "${wanted[@]}"; do
		if ! grep -Fxq -- "$extension" <<<"$installed"; then
			printf 'Required system extension %s is missing; rebuild the platform configuration\n' "$extension" >&2
			exit 1
		fi
	done
	gjs "$desktop" configure-gnome "${wanted[@]}"
fi

if [[ ${XDG_CURRENT_DESKTOP-} == *KDE* ]]; then
	if command -v kwriteconfig6 >/dev/null; then
		kwriteconfig6 --file kwinrc --group Plugins --key hyper-window-tilingEnabled --type bool true
	fi
	qdbus6 org.kde.KWin /Scripting org.kde.kwin.Scripting.start >/dev/null 2>&1 || :
fi

shopt -s nullglob dotglob
fragments=("${XDG_CONFIG_HOME:-$HOME/.config}/fontconfig/conf.d/"*.conf)
((${#fragments[@]})) || exit 0

gjs "$desktop" flatpak-apps | while IFS= read -r id; do
	app=$HOME/.var/app/$id
	[[ -d $app ]] || continue
	target=$app/config/fontconfig/conf.d
	mkdir -p "$target"
	changed=false
	for fragment in "${fragments[@]}"; do
		destination=$target/${fragment##*/}
		if ! cmp -s "$fragment" "$destination"; then
			cp -T "$fragment" "$destination"
			changed=true
		fi
	done
	$changed || continue
	for cache in "$app/cache/fontconfig/"*cache-*; do
		if [[ -f $cache || -L $cache ]]; then
			rm -f "$cache"
		fi
	done
done
