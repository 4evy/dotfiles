#!/usr/bin/env bash
# shellcheck shell=bash
set -euo pipefail

die() {
	printf '%s: %s\n' "${0##*/}" "$*" >&2
	exit 1
}

usage() {
	cat <<-EOF
		Usage: ${0##*/} bundle [--prefix PATH] [--file PATH] [--user USER] [--upgrade]

		--prefix    Homebrew installation prefix
		--file      Brewfile path (default: Brewfile in DOTFILES_REPO or the checkout)
		--user      Run as this login user (requires root on macOS)
		--upgrade   Update Homebrew before installing and upgrading packages
		-h, --help  Show this help
	EOF
}

prefix=
file=
user=
operation=
mode=--no-upgrade
set_option() {
	[[ -n $2 ]] || die "$1 requires a value"
	case $1 in
		--prefix) prefix=$2 ;;
		--file) file=$2 ;;
		--user) user=$2 ;;
	esac
}

while (($#)); do
	case $1 in
		-h | --help)
			usage
			exit 0
			;;
		bundle)
			[[ -z $operation ]] || die 'Expected a single bundle command'
			operation=bundle
			;;
		--upgrade) mode=--upgrade ;;
		--prefix | --file | --user)
			[[ $# -ge 2 && $2 != --* ]] || die "$1 requires a value"
			set_option "$1" "$2"
			shift
			;;
		--prefix=* | --file=* | --user=*) set_option "${1%%=*}" "${1#*=}" ;;
		*) die "Unexpected argument: $1" ;;
	esac
	shift
done
[[ $operation == bundle ]] || die 'Expected bundle; see --help'

if [[ -z $prefix ]]; then
	if [[ $OSTYPE == darwin* ]]; then
		prefix=/opt/homebrew
	else
		prefix=/home/linuxbrew/.linuxbrew
	fi
fi
if [[ -z $file ]]; then
	root=${DOTFILES_REPO-$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)}
	file=${root:+$root/}Brewfile
fi

exec </dev/null
if [[ -n $user ]]; then
	[[ $OSTYPE == darwin* && $EUID -eq 0 ]] || die '--user requires root on macOS'
	uid=$(/usr/bin/id -u -- "$user")
	[[ $file == /* ]] || file=$PWD/$file
	set -- bundle --prefix "$prefix" --file "$file"
	if [[ $mode == --upgrade ]]; then set -- "$@" --upgrade; fi
	exec /bin/launchctl asuser "$uid" \
		/usr/bin/sudo --preserve-env=PATH,SUDO_ASKPASS,DOTFILES_SUDO_PASSWORD \
		-H -u "$user" -- "$BASH" "$0" "$@"
fi

home=~
export PATH="$prefix/bin:$prefix/sbin:$home/.local/bin:${PATH-/usr/bin:/bin:/usr/sbin:/sbin}"
export HOMEBREW_NO_AUTO_UPDATE=1
brew=$prefix/bin/brew
if [[ $OSTYPE == darwin* ]]; then
	unset SUDO_USER HOMEBREW_SUDO_USER SSH_TTY HOMEBREW_SSH_TTY
fi

update_sandbox() {
	[[ -e $sandbox ]] || return 0
	local status
	if /usr/bin/grep -q -- "$1\$" "$sandbox"; then
		/usr/bin/sed -i '' "s/$1\$/$2/" "$sandbox"
	else
		status=$?
		if ((status != 1)); then return "$status"; fi
	fi
}

restore_sandbox() {
	local status=$? restore_status=0
	update_sandbox "$temporary_rule" "$denied_rule" || restore_status=$?
	exit "$((status == 0 ? restore_status : status))"
}

# Update Brew itself before editing its source, never while the rule is patched
if [[ $mode == --upgrade ]]; then "$brew" update; fi
if [[ $OSTYPE == darwin* ]]; then
	sandbox=$prefix/Library/Homebrew/extend/os/mac/sandbox.rb
	[[ $sandbox == /* ]] || sandbox=./$sandbox
	denied_rule='        (deny mach-lookup)'
	# Mark only our temporary rule so cleanup preserves existing allows
	temporary_rule='        (allow mach-lookup) ; dotfiles bundle'
	trap restore_sandbox EXIT
	trap 'exit 130' INT
	trap 'exit 143' TERM
	update_sandbox "$denied_rule" "$temporary_rule"
fi
"$brew" bundle install "$mode" --file "$file"
