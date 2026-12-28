#!/usr/bin/env bash
# shellcheck shell=bash
set +x
set -euo pipefail

mode=${1-}
export DOTFILES_HOMEBREW_UPGRADE=${2-}

die() {
	printf 'apply: %s\n' "$*" >&2
	exit 1
}
log() { printf '\n==> %s\n' "$*"; }

[[ $mode == plan || $mode == run ]] || die 'Use just apply to select a plan'
shift 2
((EUID != 0)) || die 'Do not run as root; privileged tasks use sudo'
case $OSTYPE in
	darwin*)
		[[ $(uname -m) == arm64 ]] || die 'Use a native Apple Silicon terminal, not Rosetta'
		prefix=/opt/homebrew
		;;
	linux*)
		[[ -e /etc/NIXOS || -e /usr/bin/bootc ]] || die 'Linux activation supports only BlueBuild and NixOS'
		prefix=/home/linuxbrew/.linuxbrew
		;;
	*) die "Unsupported platform: $OSTYPE" ;;
esac
brew=$prefix/bin/brew
script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
cd -- "$script_dir/../.."

brew_tools() {
	/usr/bin/osascript -l JavaScript - "$PWD/data/homebrew/tools.json" "$prefix" <<-'JS'
		ObjC.import("Foundation");
		function run([file, prefix]) {
			const source = $.NSString.stringWithContentsOfFileEncodingError(
				file, $.NSUTF8StringEncoding, null,
			);
			return JSON.parse(ObjC.unwrap(source))
				.filter((tool) => tool.bootstrap)
				.map(({ formula, path }) => `${prefix}/opt/${formula}/${path}`)
				.join(":");
		}
	JS
}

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
		if [[ $mode == run ]]; then
			gnu_paths=$(brew_tools)
			if [[ -n $gnu_paths ]]; then paths=$paths:$gnu_paths; fi
		fi
	fi
	paths=$paths:$prefix/bin:$prefix/sbin:/nix/var/nix/profiles/default/bin:$HOME/.nix-profile/bin
fi
if [[ $mode == run ]] && bun=$(command -v bun); then
	paths=${bun%/*}:$paths
fi
export PATH="$paths:${PATH-/usr/bin:/bin}"

sudo_ready=false
sudo_dir=
keepalive=
bun_dir=
cleanup() {
	if [[ -n $keepalive ]]; then
		kill "$keepalive" 2>/dev/null || :
		wait "$keepalive" 2>/dev/null || :
	fi
	if [[ -n $sudo_dir ]]; then rm -rf "$sudo_dir"; fi
	if [[ -n $bun_dir ]]; then rm -rf "$bun_dir"; fi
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
	if ! sudo -n -k -v >/dev/null 2>&1; then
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
	pin=$PWD/data/homebrew/installer.json
	checksum=${HOMEBREW_INSTALLER_CHECKSUM-$(/usr/bin/plutil -extract sha256 raw -expect string "$pin")}
	checksum=${checksum#sha256:}
	[[ $checksum =~ ^[[:xdigit:]]{64}$ ]] || die 'Homebrew installer requires a valid SHA-256 checksum'
	if [[ ${HOMEBREW_INSTALLER_URL+x} ]]; then
		url=$HOMEBREW_INSTALLER_URL
	else
		revision=$(/usr/bin/plutil -extract revision raw -expect string "$pin")
		url=https://raw.githubusercontent.com/Homebrew/install/$revision/install.sh
	fi
	temporary=$(mktemp -d)
	trap 'rm -rf "$temporary"' EXIT
	installer=$temporary/homebrew-install.sh
	log 'Downloading the Homebrew installer'
	curl -fsSL --retry 3 --retry-all-errors --retry-delay 1 -o "$installer" -- "$url"
	(
		cd -- "$temporary" &&
			printf '%s  homebrew-install.sh\n' "$checksum" | shasum -a 256 -c -
	) >/dev/null || die 'Homebrew installer checksum mismatch'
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
		tools/setup/configure-bootc.sh /nix/var/nix/profiles/dotfiles-farstep
	fi
}

install_userland() {
	if ! $darwin_activated; then
		ensure_sudo
		local bundle=("$BASH" "$script_dir/homebrew.sh" bundle --prefix "$prefix")
		if [[ $DOTFILES_HOMEBREW_UPGRADE == 1 ]]; then bundle+=(--upgrade); fi
		if [[ $OSTYPE == darwin* ]]; then
			# Only launchctl and sudo run as root; the checkout stays unprivileged
			sudo --preserve-env=DOTFILES_SUDO_PASSWORD,SUDO_ASKPASS \
				/bin/launchctl asuser "$(id -u)" \
				/usr/bin/sudo --preserve-env=PATH,SUDO_ASKPASS,DOTFILES_SUDO_PASSWORD \
				-H -u "$(id -un)" -- "${bundle[@]}" </dev/null
		else
			"${bundle[@]}" </dev/null
		fi
	fi
	"$prefix/bin/rustup" toolchain install stable --profile default \
		--component rustfmt --component clippy --component rust-analyzer --component rust-src
}

bootstrap_bun() {
	local platform system name checksum asset_url archive='' expected='' url=''
	case "$(uname -sm)" in
		'Darwin arm64') platform=aarch64-darwin ;;
		'Linux x86_64') platform=x86_64-linux ;;
		*) die 'Bun bootstrap requires Apple Silicon macOS or x86_64 Linux' ;;
	esac

	while IFS=$'\t' read -r system name checksum asset_url; do
		if [[ $system == "$platform" ]]; then
			archive=$name
			expected=$checksum
			url=$asset_url
			break
		fi
	done <data/nix/bun-assets.tsv
	[[ -n $archive && -n $expected && -n $url ]] || die 'Missing Bun bootstrap pin'

	bun_dir=$(mktemp -d)
	curl -fsSL --retry 3 --retry-delay 1 -H 'Accept: application/octet-stream' \
		"$url" -o "$bun_dir/bun.zip"
	if ! (
		cd -- "$bun_dir" || exit
		if command -v sha256sum >/dev/null 2>&1; then
			printf '%s  bun.zip\n' "$expected" | sha256sum -c -
		else
			printf '%s  bun.zip\n' "$expected" | shasum -a 256 -c -
		fi
	) >/dev/null; then
		die 'Bun bootstrap checksum mismatch'
	fi
	unzip -q "$bun_dir/bun.zip" -d "$bun_dir"
	export PATH="$bun_dir/$archive:$PATH"
}

apply_dotfiles() {
	if ! command -v bun >/dev/null; then bootstrap_bun; fi
	# Hjem and its hooks still use the workspace's pinned runtime dependencies
	if ! bun --no-install - <<-'JS' >/dev/null 2>&1
		import manifest from "./package.json";
		import "effect";
		import "@effect/platform-bun";
		for (const name of Object.keys(manifest.dependencies))
			require.resolve(name.startsWith("@dotfiles/") ? `${name}/package.json` : name);
		for (const name of ["effect", "@effect/platform-bun"]) {
			if (require(`${name}/package.json`).version !== manifest.dependencies[name])
				process.exit(1);
		}
	JS
	then
		bun install --frozen-lockfile
	fi
	just hjem _files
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

for name; do
	case $name in
		homebrew) step 'Prepare Homebrew' homebrew ;;
		uv)
			if [[ ! -f $prefix/bin/uv || ! -x $prefix/bin/uv ]]; then
				HOMEBREW_NO_ASK=1 step 'Install uv' "$brew" install --formula uv
			fi
			;;
		nix) step 'Prepare Nix' install_nix ;;
		host) step "$host_action" configure_host ;;
		userland) step 'Install Homebrew tools and Rust' install_userland ;;
		dotfiles) step 'Apply Hjem dotfiles' apply_dotfiles ;;
		*) die "Unknown step: $name" ;;
	esac
done
if $packages_switched; then just hjem _refresh; fi
