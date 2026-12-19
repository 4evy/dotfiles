#!/usr/bin/env bash
# shellcheck shell=bash
#                                                         ⡖⠲⠤⠎⠙⣄⡴⢦
#                                                      ⢠⡖⠒⢃⢴⡒⠚⠒⣲⢄⠸⠤⢤
#                                                      ⣀⠽⢰⠃ ⣳⠤⢴⡃ ⢳ ⡞
#                ⣀⡤⣖⡾⢿⠭⠭⠭⠭⠽⣶⡦⣄⡀                        ⠣⡄⢺⠒⠒⣇ ⢀⡗⠒⢺⠂⢉⡆
#             ⢀⣴⣯⢟⣩  ⣞    ⡴⠃⠈⠑⠯⣳⣄                      ⢰⠃⠘⢆⢀⡞⠉⠙⣆⢀⠞⠸⣅
#           ⢀⣴⡿⢋⣼⣋   ⠈    ⠁   ⢀⡬⠿⡷⣄                    ⠈⠉⢹ ⣙⡒⠲⠒⠚⠁⡖⠒⠋
#          ⢀⣞⡞⢠⠏ ⠈            ⠋  ⠘⢞⣆                     ⠈⠛⠁⠱⠤⠋⠙⠒⠃
#          ⣞⡞⢣⣏      ⢀⡤⠔⠒⠒⠦⢄⡀    ⣀⣈⣾⡆
#         ⢸⠙ ⢸      ⢰⠋      ⠙⢆  ⠈⠁ ⢸⢹
#         ⢸  ⢸      ⢸ ⣸⣿⣿⡀   ⠈⡆    ⠈⣿
#         ⢸  ⢸⡀     ⠈⠳⠼⠿⠿     ⡇  ⠒⣲⢤⣿
#         ⠸⡄  ⢳⡀             ⢠⠇  ⢠⢷⣿⣾⣇
#          ⢳⡀  ⠳⣄           ⣠⠏ ⠠⢤⣸⣾⣳⣻⢸
#           ⢳⡀  ⠈⠓⠦⣄⣀   ⢀⣀⠴⠚⠁    ⣻⣷⠧⢽⢸
#            ⠙⢦⡀    ⠈⠉⠉⠉⡁   ⠘⡆  ⣠⢾⢹⣙⣺⡼
#              ⠙⠦⣄⡀    ⢀⡇    ⣳⡤⠞⠁ ⢯⡓⣳⠃
#                 ⠉⠓⠲⠤⠤⠼⠦⠤⠴⠒⠋⠁     ⠉      ⢠⠤⠤⠤⠤⠤⠤⠤⠤⠤⠤⠤⠤⠤⠤⠤⠤⠤⠤⠤⠤⠤⠤⠤⠤⠤⢤
#                                         ⡏ ⢰⠒⢲⡖⢲⡖⠒⣶⠒⣶⠒⢲⡖⢲⡖⠒⣶⠒⣶⠒⢲⡖⢲⡖⠚⣇
#                                        ⢸⠁ ⢨⠭⢭⡭⢭⡭⠭⣭⠭⣭⠭⢭⡭⢭⡭⠭⣭⠭⣭⠭⢭⡭⢭⡭⠭⡝⡆
#                                        ⡏  ⢨⠭⢭⡭⢭⡭⠭⣭⠭⣭⠭⢭⡭⢭⡭⠭⣭⠭⣭⠭⢭⡭⢭⡭⠭⡅⢹⡀
#                                       ⢸⠁  ⠘⠒⠚⠓⠚⠓⠒⡿⠶⠿⠶⠾⠷⠾⠷⠶⠿⠶⢿⠒⠚⠓⠚⠓⠒⠃ ⢳
#                                       ⠯⠭⠭⠭⠭⠭⠭⠭⠭⠭⠭⠭⠭⠭⠭⠭⠭⠭⠭⠭⠭⠭⠭⠭⠭⠭⠭⠭⠭⠭⠭⠭⠇

# Bash-specific interactive setup.
# shellcheck disable=SC2154

# Load shared aliases and functions.

if [[ -r "$HOME/.config/shell/interactive.common.sh" ]]; then
	# shellcheck source=/dev/null
	source "$HOME/.config/shell/interactive.common.sh"
fi

# Add fuzzy paths without discarding native completion functions or options
# Without fzf, leave command-specific and lazy-loaded completions untouched
if declare -F _fzf_setup_completion >/dev/null 2>&1; then
	_fzf_setup_completion path python python3 pip pip3
fi

# Keep native Readline completion on older Bash and partial installations
if ((BASH_VERSINFO[0] > 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] >= 3))) &&
	[[ -r "$HOME/.fzf-tab-completion/bash/fzf-bash-completion.sh" ]] &&
	type -P fzf tac >/dev/null; then
	# shellcheck source=/dev/null
	source "$HOME/.fzf-tab-completion/bash/fzf-bash-completion.sh"
	_dotfiles_fzf_tab() {
		# A fixed height skips the plugin's blocking cursor-position query
		local FZF_TMUX_HEIGHT="${FZF_TMUX_HEIGHT:-40%}"
		local FZF_COMPLETION_OPTS="--bind=tab:accept ${FZF_COMPLETION_OPTS-}"
		fzf_bash_completion
	}
	bind -m emacs-standard -x '"\C-i":_dotfiles_fzf_tab'
	bind -m vi-insert -x '"\C-i":_dotfiles_fzf_tab'
fi
