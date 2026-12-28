#!/usr/bin/env bash
# shellcheck shell=bash
set -euo pipefail

die() {
	printf 'apply: %s\n' "$*" >&2
	exit 1
}

if [[ $OSTYPE == darwin* ]]; then
	available=(homebrew uv nix host userland dotfiles)
elif [[ -e /etc/NIXOS ]]; then
	available=(host dotfiles)
else
	available=(homebrew nix userland host dotfiles)
fi

help() {
	cat <<-EOF
		Usage: just apply [--plan] [--upgrade] [--from STEP | --only STEP [STEP ...] ...]

		--plan      Preview the steps without applying them
		--upgrade   Update Homebrew and upgrade packages
		--from      Start at STEP and run all following steps
		--only      Run the named steps in activation order; repeat to add steps
		-h, --help  Show this help

		Steps on this platform: ${available[*]}
	EOF
}

mode=run
upgrade=0
from=
only=
select_step() {
	local option=$1 name=$2 step
	for step in "${available[@]}"; do
		[[ $step != "$name" ]] || break
	done
	[[ $step == "$name" ]] || die "Unknown step: $name (choose from ${available[*]})"
	if [[ $option == --from ]]; then
		[[ -z $only ]] || die '--from and --only are mutually exclusive'
		[[ -z $from ]] || die '--from may be given only once'
		from=$name
	else
		[[ -z $from ]] || die '--from and --only are mutually exclusive'
		only+=" $name "
	fi
}

while (($#)); do
	case $1 in
		--plan) mode=plan ;;
		--upgrade) upgrade=1 ;;
		-h | --help)
			help
			exit 0
			;;
		--from | --only)
			(($# >= 2)) || die "$1 requires a step"
			select_step "$1" "$2"
			shift
			;;
		--from=* | --only=*) select_step "${1%%=*}" "${1#*=}" ;;
		-*) die "Unknown option: $1" ;;
		*)
			[[ -n $only ]] || die "Unexpected argument: $1"
			select_step --only "$1"
			;;
	esac
	shift
done

steps=()
for name in "${available[@]}"; do
	if [[ -n $from ]]; then
		[[ $name == "$from" ]] || continue
		from=
	fi
	if [[ -z $only || $only == *" $name "* ]]; then
		steps+=("$name")
	fi
done

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
exec "$BASH" "$script_dir/workstation.sh" "$mode" "$upgrade" "${steps[@]}"
