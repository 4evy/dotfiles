#!/usr/bin/env bash
# shellcheck shell=bash
#                   ⢀⣀⠤⠤⠤⠤⠤⢄⣀
#                 ⢀⡴⠟⠋⠉   ⠈⠉⠛⠷⣄
#                ⢠⠏  ⣠⠖⠊⠉⠉⠒⢦⡀⣠⠼⢷
#               ⠠⡏⣉⠹⣼⠁ ⣴⣺⣶⡄ ⢹⡇⢰⡚⣧
#              ⠰⣄⡏⣁⡴⣇  ⣿⣕⣽⡇ ⢀⡷⠤⠤⡟
#                ⢿⡁ ⠘⣄ ⠈⠛⠋ ⢀⡜  ⣸⠇
#                ⠈⢿⣦⡀⠈⠑⠲⠤⠴⠒⠉ ⣠⣾⠏
#                  ⠙⠯⣶⡤   ⠠⣴⡮⠟⠁
#                     ⠉⢹⠉⢹⠉⠁
#                     ⢀⣸⠤⢼⣀
#                     ⠘⢺⠤⢼⠚
#                     ⢠⢾⠒⢺⢦                      ⢀⣠⣤⣤⣖⣦⣤⣤⣀
#                     ⠈⢹⠉⢹⠉                   ⢀⣤⣾⣿⠍⠁⡇  ⢰⠋⠙⠿⣦⣄
#                      ⢸ ⢸                   ⢠⡾⢫⠞⠇     ⠈  ⢰⠚⠻⣦
#                      ⢸ ⢸                  ⢠⡿⢧⡃    ⣀⡤⠤⢤⣀   ⢀⣹⣧
#                      ⢸ ⢸⠤⠤⠤⠤⠤⠤⠤⠤⠤⡄        ⡞⠃⡞    ⡸⠁⣀⡀ ⠈⠳⡄ ⠉ ⢿⡆
#                      ⢸ ⢸     ⠐⠒⠒⠂⡇        ⡇ ⢧    ⠹⣼⣿⡿   ⢳ ⢠⢤⣸⡇
#                      ⢸ ⢸     ⠐⠒⠒⠂⡇        ⢳ ⠘⣆         ⢀⡏ ⢀⢿⣿⣧
#                      ⢸ ⢸⠒⠒⠒⠒⢲    ⡇        ⠈⢇ ⠈⠣⣄     ⢀⣠⠞ ⠐⢾⣿⡯⣿
#                      ⣸⣀⣸⡀   ⢸⠈⠉⠉⠁⡇         ⠈⢣⡀ ⠈⠙⠒⠒⠒⡚⠉ ⢦  ⣸⣿⣯⣿
#                     ⠸⢽⠤⢼⠽   ⠸⠤⠤⠤⠤⠇           ⠉⠲⢤⣀  ⢠⠇ ⢀⣸⠶⠊⠁⢯⣺⠏
#                      ⠈ ⠈                        ⠈⠉⠉⠛⠋⠉⠉

# Login bash reads this instead of ~/.bashrc; delegate so env setup stays in
# one place.

# SSH follows the account shell from passwd. Hand interactive SSH logins to
# Zsh even before the privileged system role has reconciled that account field.
if [[ $- == *i* && -n "${SSH_CONNECTION:-}" &&
	-z "${BASH_EXECUTION_STRING+x}" && -x /bin/zsh ]]; then
	# Bash has already completed the system login initialization. Starting Zsh
	# as another login shell would source /etc/profile and print Bluefin's MOTD
	# a second time.
	export DOTFILES_SSH_ZSH_HANDOFF=1
	exec /bin/zsh
fi

# shellcheck source=/dev/null
[[ -r "$HOME/.bashrc" ]] && source "$HOME/.bashrc"
