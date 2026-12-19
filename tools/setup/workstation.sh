#!/usr/bin/env bash
# shellcheck shell=bash
set +x
set -euo pipefail

# setup.ts passes ordered step names and a platform-specific bundle command
mode=$1
read -r -a steps <<<"$2"
shift 2
prefix=$DOTFILES_BREW_PREFIX
brew=$prefix/bin/brew

die() {
	printf 'apply: %s\n' "$*" >&2
	exit 1
}
log() { printf '\n==> %s\n' "$*"; }

[[ $mode == plan || $mode == run ]] || die 'Use just apply to select a plan'
((EUID != 0)) || die 'Do not run as root; privileged tasks use sudo'
case $OSTYPE in
	darwin*) [[ $(uname -m) == arm64 ]] || die 'Use a native Apple Silicon terminal, not Rosetta' ;;
	linux*) [[ -e /etc/NIXOS || -e /usr/bin/bootc ]] || die 'Linux activation supports only BlueBuild and NixOS' ;;
	*) die "Unsupported platform: $OSTYPE" ;;
esac

export UV_TOOL_BIN_DIR="$HOME/.local/bin"
if [[ $OSTYPE == linux* && -e /etc/NIXOS ]]; then
	host_action='Switch NixOS'
	paths=/run/current-system/sw/bin
else
	paths=$UV_TOOL_BIN_DIR
	if [[ $OSTYPE == linux* ]]; then
		host_action='Configure bootc services'
		paths=${XDG_STATE_HOME:-$HOME/.local/state}/hjem/standalone/current-profile/bin:$paths
	else
		host_action='Switch Darwin and reconcile macOS permissions'
		if [[ -n $DOTFILES_BREW_TOOLS ]]; then
			paths=$paths:$DOTFILES_BREW_TOOLS
		fi
	fi
	paths=$paths:$prefix/bin:$prefix/sbin:/nix/var/nix/profiles/default/bin:$HOME/.nix-profile/bin
fi
export PATH="$DOTFILES_BUN_DIR:$paths:${PATH-/usr/bin:/bin}"

sudo_ready=false
sudo_dir=
keepalive=
cleanup() {
	if [[ -n $keepalive ]]; then
		kill "$keepalive" 2>/dev/null || :
		wait "$keepalive" 2>/dev/null || :
	fi
	if [[ -n $sudo_dir ]]; then rm -rf "$sudo_dir"; fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

validate_password() {
	printf '%s\n' "$DOTFILES_SUDO_PASSWORD" | sudo -S -k -p '' -v >/dev/null 2>&1
}

read_password() {
	local attempt
	if [[ -n ${DOTFILES_SUDO_PASSWORD-} ]] && validate_password; then return; fi
	if [[ -r /etc/bleh ]]; then
		DOTFILES_SUDO_PASSWORD=$(</etc/bleh)
		if validate_password; then return; fi
	fi
	[[ -t 0 ]] || die 'Sudo authentication is required; run interactively'
	for ((attempt = 0; attempt < 3; attempt++)); do
		IFS= read -rs -p "[sudo] password for $(id -un): " DOTFILES_SUDO_PASSWORD || die 'Sudo password input closed'
		printf '\n' >&2
		if validate_password; then return; fi
		echo 'Sorry, try again' >&2
	done
	die 'Failed to validate sudo credentials'
}

ensure_sudo() {
	if $sudo_ready; then return; fi
	command -v sudo >/dev/null || die 'Privileged tasks require sudo'
	if [[ -z ${SUDO_ASKPASS-} ]] || ! sudo -n -k -v >/dev/null 2>&1; then
		read_password
		sudo_dir=$(mktemp -d)
		SUDO_ASKPASS=$sudo_dir/askpass
		DOTFILES_REAL_SUDO=${DOTFILES_REAL_SUDO:-$(command -v sudo)}
		cat >"$SUDO_ASKPASS" <<-'SH'
			#!/bin/sh
			printf '%s\n' "${DOTFILES_SUDO_PASSWORD:?}"
		SH
		# Both sudo calls must share the wrapper's parent-PID ticket
		cat >"$sudo_dir/sudo" <<-'SH'
			#!/bin/sh
			"$DOTFILES_REAL_SUDO" -A -v || exit "$?"
			"$DOTFILES_REAL_SUDO" "$@"
			exit "$?"
		SH
		chmod 700 "$SUDO_ASKPASS" "$sudo_dir/sudo"
		export DOTFILES_SUDO_PASSWORD DOTFILES_REAL_SUDO SUDO_ASKPASS
		export PATH="$sudo_dir:$PATH"
		"$DOTFILES_REAL_SUDO" -A -v
		(
			trap 'kill "$timer" 2>/dev/null || :; exit' TERM
			while :; do
				sleep 45 &
				timer=$!
				wait "$timer"
				"$DOTFILES_REAL_SUDO" -A -v >/dev/null 2>&1 || :
			done
		) &
		keepalive=$!
	fi
	sudo_ready=true
}

install_homebrew() (
	checksum=${HOMEBREW_INSTALLER_CHECKSUM#sha256:}
	[[ $checksum =~ ^[[:xdigit:]]{64}$ ]] || die 'Homebrew installer requires a valid SHA-256 checksum'
	temporary=$(mktemp -d)
	trap 'rm -rf "$temporary"' EXIT
	installer=$temporary/homebrew-install.sh
	log 'Downloading the Homebrew installer'
	curl -fsSL --retry 3 --retry-all-errors --retry-delay 1 -o "$installer" -- "$HOMEBREW_INSTALLER_URL"
	printf '%s  %s\n' "$checksum" "$installer" | shasum -a 256 -c - >/dev/null || die 'Homebrew installer checksum mismatch'
	log "Installing Homebrew into $prefix"
	NONINTERACTIVE=1 bash "$installer"
)

homebrew() {
	local version
	if [[ $OSTYPE == darwin* ]]; then
		version=$(sw_vers -productVersion)
		((${version%%.*} >= 27)) || die "macOS 27+ is required; found $version"
	fi
	if [[ ! -f $brew || ! -x $brew ]]; then
		ensure_sudo
		if [[ $OSTYPE == darwin* ]]; then
			install_homebrew
		else
			log 'Activating image-provisioned Homebrew'
			sudo systemctl start brew-setup.service
		fi
	fi
	[[ -f $brew && -x $brew ]] || die "Homebrew did not create $brew"
	[[ $("$brew" --prefix) == "$prefix" ]] || die 'Homebrew reported an unexpected prefix'
}

install_uv() {
	if [[ ! -f $prefix/bin/uv || ! -x $prefix/bin/uv ]]; then
		HOMEBREW_NO_ASK=1 "$brew" install --formula uv
	fi
}

packages_switched=false
install_nix() {
	ensure_sudo
	if [[ $OSTYPE == darwin* ]] && ! command -v just >/dev/null; then
		HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_ASK=1 "$brew" install just
	fi
	just nix _ensure
	if [[ $OSTYPE == linux* ]]; then
		tools/setup/nix.sh
		just hjem _packages switch
		packages_switched=true
	fi
}

darwin_activated=false
configure_host() {
	ensure_sudo
	if [[ $OSTYPE == darwin* ]]; then
		tools/setup/darwin/activate.sh
		darwin_activated=true
	elif [[ -e /etc/NIXOS ]]; then
		sudo nixos-rebuild switch --flake "$PWD#nixos"
	else
		tools/setup/configure-bootc.sh "$DOTFILES_FARSTEP_PROFILE"
	fi
}

install_userland() {
	if ! $darwin_activated; then
		ensure_sudo
		"$@" </dev/null
	fi
	"$prefix/bin/rustup" toolchain install stable --profile default \
		--component rustfmt --component clippy --component rust-analyzer --component rust-src
}

step() {
	local description=$1
	shift
	if [[ $mode == plan ]]; then
		printf '%s: %s\n' "$name" "$description"
	else
		log "$description"
		"$@"
	fi
}

for name in "${steps[@]}"; do
	case $name in
		homebrew) step 'Prepare Homebrew' homebrew ;;
		uv) step 'Install uv' install_uv ;;
		nix) step 'Prepare Nix' install_nix ;;
		host) step "$host_action" configure_host ;;
		userland) step 'Install Homebrew tools and Rust' install_userland "$@" ;;
		dotfiles) step 'Apply Hjem dotfiles' just hjem _files ;;
		*) die "Unknown step: $name" ;;
	esac
done
if $packages_switched; then just hjem _refresh; fi
