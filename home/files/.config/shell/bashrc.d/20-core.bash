#!/usr/bin/env bash
# shellcheck shell=bash
#                      ⢀⡀   ⢠⠖⠒⡆
#                     ⢺⠉⠉⠲⣄⡤⠋  ⠹⣄⣀⡤⠖⠲⡄
#                     ⣸    ⣀⣀⣀⣀⡀ ⠉   ⡇
#                ⢰⠋⠉⠉⠉ ⢀⡴⣞⠉⠁   ⠉⢙⡶⣄  ⢣⣀⣀⣠⡀
#                ⠈⢧⡀ ⢀⡴⠁ ⠘⢆    ⢀⠎  ⠱⣄    ⡷         ⢀⣤⠶⠒⠒⠲⢦⣄
#                ⣀⡼⠁ ⡞    ⢈⡧⠒⠒⠢⣏    ⠘⡆ ⢠⠞         ⢠⣟⣁⡴⠒⡒⠲⣄⡽⣧
#              ⢸⠉⠁  ⢸⠁   ⢠⠋    ⠈⢣    ⢹ ⠈⠣⣄⡀      ⢠⣸⣆⣿ ⣿⣻⡇⢸⣞⣻⠇
#              ⠈⠓⠦⡀ ⢸⠉⠉⠉⠉⠹⡀     ⡸⠉⠉⠉⠉⢹    ⢹       ⠸⣇⠘⢦⣈⣋⣠⠞⢀⡾
#                ⢀⡽ ⠈⣇    ⠙⡦⣀⣀⡠⡞⠁   ⢀⡏ ⢠⠖⠋⠉        ⠘⠿⣦⣀⣀⣠⡾⠟
#               ⢠⡎   ⠘⢦   ⡜⠁   ⠙⡄  ⢠⠞  ⠻⡄             ⣸⣸⡀
#                ⠳⠒⠒⠲⡀ ⠑⢦⣞      ⢘⣦⠖⠁    ⣹            ⠈⣻⣺⡋
#                    ⡇   ⠈⠉⠓⠒⠒⠒⠋⠉  ⢰⠊⠉⠉⠉⠁            ⠈⢻⢺⠋
#                    ⢧⣀⡤⠞⠓⢦   ⡠⠖⢦⡀ ⢸⡀                 ⢸⢸
#                         ⠈⣇⣀⡼⠁  ⠈⠛⠉                  ⢸⢸⠒⠒⠒⢒⣒⢲
#                                                     ⢸⢸   ⠐⠒⢸
#                                                     ⢸⢸⠉⠉⢹⠠⠤⢸
#                                                    ⠘⢿⢽⠟ ⠘⠒⠒⠚

# 02 / shell options
# Keep interactive pipelines, history, completion, and globbing predictable.
set -o pipefail
shopt -s \
	cdspell \
	checkwinsize \
	cmdhist \
	extglob \
	histappend \
	histreedit \
	histverify \
	lithist \
	no_empty_cmd_completion

# Bash enables the supported options even when older releases reject others
shopt -s \
	array_expand_once \
	autocd \
	dirspell \
	globasciiranges \
	globskipdots \
	globstar \
	progcomp_alias 2>/dev/null || true

# 03 / startup helpers
# Resolve real binaries before generated init scripts replace command names.

_dotfiles_command_path() {
	type -P -- "$1"
}

# 04 / dotfiles repository
# DOTFILES_REPO takes priority, followed by platform defaults.

_dotfiles_repo_path="${DOTFILES_REPO:-}"
if [[ -z "$_dotfiles_repo_path" ]]; then
	if [[ $OSTYPE == darwin* ]]; then
		_dotfiles_repo_candidates=("$HOME/Developer/dotfiles" "$HOME/dotfiles")
	else
		_dotfiles_repo_candidates=("$HOME/dotfiles")
	fi
	for _dotfiles_repo_candidate in "${_dotfiles_repo_candidates[@]}"; do
		[[ -f "$_dotfiles_repo_candidate/Justfile" ]] || continue
		[[ -f "$_dotfiles_repo_candidate/flake.nix" ]] || continue
		_dotfiles_repo_path="$_dotfiles_repo_candidate"
		break
	done
fi
if [[ -z "$_dotfiles_repo_path" ]]; then
	_dotfiles_repo_path="$HOME/dotfiles"
fi
if [[ -d "$_dotfiles_repo_path" ]]; then
	_dotfiles_repo_path="$(
		CDPATH='' builtin cd -P -- "$_dotfiles_repo_path" 2>/dev/null &&
			pwd ||
			printf '%s\n' "$_dotfiles_repo_path"
	)"
fi
unset _dotfiles_repo_candidate _dotfiles_repo_candidates
