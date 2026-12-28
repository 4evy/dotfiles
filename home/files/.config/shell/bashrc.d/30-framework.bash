#!/usr/bin/env bash
# shellcheck shell=bash
#                      ⢀⣀⡀
#                ⢠⠖⠲⣄ ⣠⠃ ⠹⡄ ⢀⡤⣄
#                ⢸  ⠈⠉⠁   ⠉⠛⠁ ⢠⠃
#            ⡴⠉⠒⠒⠉⢀⡤⡖⠋⠉⠉⠉⠉⠓⡦⣄ ⠘⣄⣀⣀⡀
#            ⠙⣄  ⡴⠋ ⠙⣄   ⢀⡜⠁⠈⠳⡄   ⣹
#           ⣀⡤⠏ ⡼⠁   ⣸⠖⠒⠒⢾⡀   ⠹⡄ ⡞⠁
#          ⢸⠁   ⣇⣀⣀⣀⣸⠁    ⢹⣀⣀⣀⣀⡇ ⠙⠢⢄                              ⣠⣴⠶⡶⠶⢶⣶⣤⡀
#           ⠉⠲⡄ ⡇   ⠸⣄   ⢀⡼    ⡇  ⣀⡼                            ⣠⣾⣿⡋ ⠃ ⠘ ⢈⠿⣧⡀
#           ⢀⡴⠃ ⠹⡄   ⣸⠓⠒⠒⢻⡀   ⡼⠁⢠⡏⠁      ⢠⠴⢤⡀⢀⠞⠉⢧ ⢀⣠⣀          ⢰⣿⣎   ⣠⠤⠤⣄  ⣘⣷
#           ⠸⣄⣀⣀⡀⠙⢦⡀⡴⠁    ⠱⡄⣠⠞⠁  ⠱⡄      ⣸  ⠉⢉⣀⣀⠈⠑⠋ ⢸          ⡏⢸   ⢸⢠⣦ ⠈⢳  ⢸⡇
#               ⢱  ⠉⠓⠦⠤⠤⠤⠤⠖⠋⠁⢠⠔⠒⠢⠜⠁  ⠠⡏⠉⠉⠁⡠⠖⠉⢁⣠⣀⠉⠑⠦⡀⠘⠦⠤⢤       ⢇⠘⣆  ⠈⠛⠋  ⣸ ⢹⣿⣇
#               ⢎⡀⣀⠴⠦⡄  ⢀⡤⢤⡀ ⢸        ⢙⠆⢀⠞ ⣰⣞⡉⣼⣂⢩⣶⡀⠘⢆ ⢀⡼⠁      ⠘⣆⠈⠣⣄⡀  ⣀⡴⠃⠐⣿⣿⣿
#                ⠉⠁  ⠹⣄⣀⠎  ⠙⠒⠋      ⢰⠚⠉ ⡜ ⢠⢇⢩⠟⡛⠟⢯⠡⢧ ⠘⡄⠸⢄⡀       ⠈⠢⣄ ⠉⠉⣻⠁⠈⣇⡤⢻⣿⡟
#                                   ⠈⠓⢤ ⢇ ⠸⡍⢻⡥⠐⡈⡼⢋⡽ ⢀⠇ ⢀⣹         ⠈⠙⠒⠒⠓⠒⠚⠉  ⠉⠁
#                                    ⢠⠞ ⠘⣄ ⢻⡞⢋⢳⠛⡙⣶⠃⢀⡜ ⣜⠉
#                                    ⠹⠤⠤⣄⠈⠢⣄⠈⠑⠺⠓⠉⢀⡤⠊  ⠈⡧
#                                       ⢸  ⣀⠉⠑⠒⠒⠉⠁ ⢰⠋⠉⠉⠁
#                                       ⠘⠲⠚⠁⠹⡄⢀⡜⠉⠳⢤⠼
#                                            ⠉⠉

# 05 / Oh My Bash
# Load the framework before shared aliases and functions.
export OSH="$HOME/.oh-my-bash"
# shellcheck disable=SC2034
OSH_THEME=""
# Hjem refreshes the external archive; never put update checks on the shell
# startup path.
# shellcheck disable=SC2034
DISABLE_AUTO_UPDATE="true"

# Keep the plugin list explicit. Zoxide already provides directory jumping;
# bashmarks also steals the Git plugin's `g` alias when it loads afterward.
# shellcheck disable=SC2034
plugins=(git)

# Search generated completions first, then Homebrew's compatibility directory
# through bash-completion's native lazy loader.
_dotfiles_bash_completion_base="${XDG_DATA_HOME:-$HOME/.local/share}/bash-completion"
BASH_COMPLETION_USER_DIR="${BASH_COMPLETION_USER_DIR:-$_dotfiles_bash_completion_base}"
case ":$BASH_COMPLETION_USER_DIR:" in
	*":$_dotfiles_bash_completion_base/homebrew:"*) ;;
	*) BASH_COMPLETION_USER_DIR+=":$_dotfiles_bash_completion_base/homebrew" ;;
esac
# Disable the eager compatibility scan; packages are loaded on demand above.
# shellcheck disable=SC2034
BASH_COMPLETION_COMPAT_DIR="/dev/null"
unset _dotfiles_bash_completion_base

# Prefer the Hjem completion framework before Oh My Bash adds its definitions
if [[ $OSTYPE == linux* ]]; then
	_dotfiles_hjem_completion="${XDG_STATE_HOME:-$HOME/.local/state}/hjem/standalone/current-profile/share/bash-completion/bash_completion"
	if [[ -z "${BASH_COMPLETION_VERSINFO[*]-}" && -r "$_dotfiles_hjem_completion" ]]; then
		# shellcheck source=/dev/null
		source "$_dotfiles_hjem_completion"
	fi
	unset _dotfiles_hjem_completion
fi

# Use Homebrew's framework when no earlier profile supplied one
if [[ -z "${BASH_COMPLETION_VERSINFO[*]-}" &&
	-n "${HOMEBREW_PREFIX:-}" &&
	-r "$HOMEBREW_PREFIX/etc/profile.d/bash_completion.sh" ]]; then
	# shellcheck source=/dev/null
	source "$HOMEBREW_PREFIX/etc/profile.d/bash_completion.sh"
fi

# shellcheck disable=SC2034
completions=(git ssh)

# Shared commands come later, after framework setup.
# shellcheck disable=SC2034
aliases=()

if [[ -r "$OSH/oh-my-bash.sh" ]]; then
	# shellcheck source=/dev/null
	source "$OSH/oh-my-bash.sh"
fi
