#!/usr/bin/env bash
# shellcheck shell=bash
#                                                     ⢀⣀⡀ ⣀⣀
#                    ⢀⣀⡤⢤⣖⣒⣒⣒⣦⠤⣄⣀                    ⢰⢫⢾⣿⣿⢿⢮⢳
#                 ⢀⡴⣺⠽⠒⠉⢩⠇   ⠈⣩⠗⠺⢽⡲⣄                 ⠈⢯⣿⣽⣼⣽⣯⠏
#               ⢀⢞⡽⢻⡵⠚⠁ ⠘⠆   ⠐⠇   ⠈⠻⣽⢆                 ⠙⢿⣻⠟⠁
#              ⡰⣻⠋⡰⠋⠳             ⡴⠋⠉⢻⡳⡀                 ⠁
#             ⡼⣽⡁⡼⠁                   ⠹⡽⡄
#            ⢰⢳⠃⢹⠓      ⢠⠔⠋⠉⠉⠉⠙⠢⣄   ⢀⡤⠤⢷⢳
#            ⡞⠈ ⡞      ⢠⠇ ⣀⣄⡀   ⠈⢧     ⠈⡟⡆
#            ⡇  ⣇      ⠘⡄⢰⣿⣿⣷    ⠈⡇     ⡇⡇
#            ⣇  ⠸⡀      ⠈⠒⠛⠟⠃     ⡇  ⠈⣹⢲⣷⡇
#            ⢸⡀  ⢳⡀              ⣰⠃  ⢠⢧⣻⣽⢹         ⢀⡀ ⢀⡤⣄
#             ⢧   ⠙⢄           ⢀⡴⠃ ⠰⠦⣼⢸⣯⣟⡟⡆        ⡏⠉⠓⠊ ⠘⠦⠚⠙⡆
#             ⠈⢣⡀   ⠙⠢⢄⣀⡀   ⣀⡠⠔⠋     ⣹⣿⠻⠬⡇⡇     ⣞⠉⠚⣡⠶⡏⠉⠉⠉⡷⢦⡘⠦⠤⣄
#               ⠙⣄      ⠉⠉⠉⢉    ⠙⡆  ⢀⣼⣹⣉⣳⢻⠁    ⢀⣨⠆⡼⠁ ⢙⡤⠤⣜⠁ ⠹⡄⢠⠏
#                ⠈⠙⢦⣀      ⢸⠃    ⢧⣠⠞⠉ ⢧⡓⢋⠎     ⢯⡀ ⡧⠤⠤⡏  ⠈⡧⠤⠤⡇⠈⠲⡄
#                   ⠈⠙⠒⠦⠤⣄⣀⣯⣀⡤⠤⠖⠚⠉     ⠉⠉       ⡼ ⢧  ⢙⠦⠤⢞⠁ ⢠⠇⡴⠚⠁
#                                              ⠘⠧⠤⣌⠳⣤⡏  ⠈⣧⡴⢋⡀⢘⡆
#                                                 ⣎⢀⡠⣍⠉⠉⣉⡁ ⡏⠈⠉
#                                                 ⠈⠉ ⠘⠦⠞ ⠉⠛⠁

# Bash startup: environment first, then ordered interactive modules.

# shellcheck source=/dev/null
[[ -r "$HOME/.bashenv" ]] && source "$HOME/.bashenv"

[[ $- == *i* ]] || return 0

_dotfiles_bash_failglob=0
if shopt -q failglob; then
	_dotfiles_bash_failglob=1
	shopt -u failglob
fi

# Expand optional directories before sourcing modules with the caller's options
_dotfiles_bash_modules=(
	"$HOME/.config/shell/bashrc.d"/*.bash
	"$HOME/.config/shell/bashrc.local.d"/*.bash
)
if ((_dotfiles_bash_failglob)); then
	shopt -s failglob
fi

for _dotfiles_bash_module in "${_dotfiles_bash_modules[@]}"; do
	[[ -f "$_dotfiles_bash_module" && -r "$_dotfiles_bash_module" ]] || continue
	# shellcheck source=/dev/null
	source "$_dotfiles_bash_module"
done

unset _dotfiles_bash_failglob _dotfiles_bash_module _dotfiles_bash_modules

# Startup-only helpers are intentionally unavailable after initialization.
unset -f _dotfiles_command_path
