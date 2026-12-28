#!/usr/bin/bash
# shellcheck shell=bash
set -euo pipefail

if [[ $EUID != 0 || $# -lt 1 || $# -gt 2 || -z $1 ]]; then
	printf 'Usage: sudo bash %s BASE_IMAGE [WIFI_PROFILE]\n' "$0" >&2
	exit 1
fi
readonly base=$1
profile=${2:-}
readonly state=/var/lib/spectrum-recovery
readonly host_key=$state/ssh_host_ed25519_key
readonly image=localhost/spectrum-recovery:latest
root=$(CDPATH='' cd -P -- "$(dirname -- "$0")/../../.." && pwd)
readonly root

uuid_pattern='^[[:xdigit:]]{8}(-[[:xdigit:]]{4}){3}-[[:xdigit:]]{12}$'
uuid=
if [[ -z $profile ]]; then
	active_connections=$(nmcli --escape no -t -f UUID,TYPE connection show --active)
	while IFS=: read -r candidate type; do
		if [[ $type == 802-11-wireless ]]; then
			uuid=$candidate
			break
		fi
	done <<<"$active_connections"
	if [[ -z $uuid ]]; then
		printf 'No active Wi-Fi profile, pass one explicitly\n' >&2
		exit 1
	fi
else
	selector=id
	if [[ $profile =~ $uuid_pattern ]]; then
		selector=uuid
	fi
	uuid=$(nmcli -g connection.uuid connection show "$selector" "$profile")
	if [[ ! $uuid =~ $uuid_pattern ]]; then
		printf 'Expected one Wi-Fi profile, pass its UUID explicitly\n' >&2
		exit 1
	fi
fi
type=$(nmcli -g connection.type connection show uuid "$uuid")
autoconnect=$(nmcli -g connection.autoconnect connection show uuid "$uuid")
permissions=$(nmcli -g connection.permissions connection show uuid "$uuid")
psk_flags=$(nmcli -g 802-11-wireless-security.psk-flags connection show uuid "$uuid")
if [[ $type != 802-11-wireless || $autoconnect != yes || -n $permissions || $psk_flags != 0 ]]; then
	printf 'Recovery needs a system-owned, autoconnect Wi-Fi profile with a stored PSK\n' >&2
	exit 1
fi
wifi_file=
connections=$(nmcli --escape no -t -f UUID,FILENAME connection show)
while IFS= read -r connection; do
	if [[ ${connection%%:*} == "$uuid" ]]; then
		wifi_file=${connection#*:}
		break
	fi
done <<<"$connections"
if [[ ! -f $wifi_file || ! -r $wifi_file ]]; then
	printf 'Selected Wi-Fi profile has no readable keyfile\n' >&2
	exit 1
fi
# Zero secret flags allow storage but do not prove the keyfile contains a PSK
if ! awk '
	/^[[:space:]]*\[/ {
		security = /^[[:space:]]*\[(wifi-security|802-11-wireless-security)\][[:space:]]*$/
	}
	security && /^[[:space:]]*psk[[:space:]]*=[[:space:]]*[^[:space:]]/ { found = 1 }
	END { exit !found }
' "$wifi_file"; then
	printf 'Selected Wi-Fi keyfile has no stored PSK\n' >&2
	exit 1
fi

# Serialize host key creation and replacement of the local recovery image
exec 9>/run/lock/spectrum-recovery.lock
flock 9
umask 077
install -d -m 0700 "$state"
if [[ ! -f $host_key ]]; then
	ssh-keygen -q -t ed25519 -N '' -C 'Spectrum initramfs recovery' \
		-f "$host_key"
fi
public_key=$(ssh-keygen -y -f "$host_key")
printf '%s\n' "$public_key" >"$host_key.pub"

# Podman splits secret options on commas, so use a private alias if necessary
if [[ $wifi_file == *,* ]]; then
	staging=$(mktemp -d -- "$state/wifi.XXXXXXXX")
	trap 'rm -rf -- "$staging"' EXIT
	ln -s -- "$wifi_file" "$staging/profile"
	wifi_file=$staging/profile
fi

# Secret changes do not invalidate Podman's cache, rebuild this small tail
TMPDIR=/var/tmp podman build --pull=never --no-cache --layers \
	--build-arg "BASE=$base" \
	--secret "id=recovery-wifi,type=file,src=$wifi_file" \
	--secret "id=recovery-host-key,type=file,src=$host_key" \
	--secret "id=recovery-host-key-pub,type=file,src=$host_key.pub" \
	--file "$root/systems/spectrum/recovery/Containerfile" \
	--tag "$image" "$root"
printf 'Private recovery image: %s\n' "$image"
ssh-keygen -lf "$host_key.pub"
