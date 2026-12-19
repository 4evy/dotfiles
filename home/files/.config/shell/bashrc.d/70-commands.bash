#!/usr/bin/env bash
# shellcheck shell=bash
#                                                       ⢀⣠⣖⣊⡀  ⣈⣒⣦⣀
#                                                      ⢠⡾⠁⣠⠤⢽⣦⣾⠥⢤⡀⠹⣦
#                                                      ⢸⡇ ⡇ ⣸⣿⣿⡀ ⡇ ⣿
#              ⢠⢤⣀⣀⡀                   ⣀⣀⣠⢤            ⢸⡹⡄⠹⣄⠹⢷⠿⢁⡼⠁⡼⣹
#            ⡤⠖⢺   ⠉⠉⠓⠒⠲⠤⢤⣀⣀⡀ ⣀⣀⣠⠤⠴⠒⠒⠋⠉⠁  ⢸⠒⠦⡄          ⠱⣜⢦⡈⠳⣄⡴⠋⣠⢞⡴⠁
#            ⡇ ⡼            ⠉⡏⠁           ⠸⡄ ⡇           ⠈⠙⠿⠦⣀⡠⠾⠟⠉
#            ⡇ ⡇  ⠐⠒⠤⠤⢄⣀⣀    ⡇   ⢀⣀⣀⠤⠤⠔⠒   ⡇ ⡇              ⢰⠈⢰
#            ⡇ ⡇         ⠉⠁  ⡇  ⠉⠁         ⡇ ⡇             ⠠⣾⣒⣺⡦
#            ⡇ ⡇  ⠐⠒⠤⠤⢄⣀⣀    ⡇   ⢀⣀⣀⠤⠤⠔⠒   ⡇ ⡇             ⢀⣼⠤⢼⣄
#            ⡇⢰⠃         ⠉⠁  ⡇  ⠉⠁         ⢳ ⡇             ⠈⢹⠒⢺⠉
#           ⢰⠁⢸   ⠐⠒⠤⠤⢄⣀⣀    ⡇   ⢀⣀⣀⠤⠤⠔⠒   ⢸ ⢱              ⢸ ⢸
#           ⢸ ⢸          ⠉⠁  ⡇  ⠉⠁         ⢸ ⢸              ⢸ ⢸
#           ⢸ ⢸   ⠐⠒⠤⠤⢄⣀⣀    ⡇   ⢀⣀⣀⠤⠤⠔⠒   ⢸ ⢸              ⢸ ⢸⠉⠉⠉⠉⢉⣉⡉⡇
#           ⢸ ⡏          ⠉⠁  ⡇  ⠉⠁         ⠈⡇⢸              ⢸ ⢸    ⠐⠒⠂⡇
#           ⢸ ⡇⠠⢤⣀⣀          ⡇         ⢀⣀⣠⠤ ⡇⢸              ⢸ ⢸⠒⠒⠒⢲   ⡇
#           ⢸⣀⠉⠓⠒⠦⠤⢭⣉⣓⠒⠢⠤⢤⣀  ⡇ ⢀⣠⠤⠤⠒⢒⣋⣩⠥⠤⠖⠒⠋⢁⣸             ⢀⣼⠤⢼⣄  ⢸⠈⠉⠁⡇
#            ⠈⠉⠙⠒⠒⠦⠤⣄⣈⡉⠙⠒⠒⠦⠤⣄⣇⡤⠤⠖⠒⠚⠉⣉⣀⡤⠤⠖⠒⠚⠉⠉              ⠈⠹⠒⠺⠉  ⠈⠉⠉⠉⠁
#                     ⠉⠉⠙⠒⠲⠤  ⠠⠴⠒⠚⠉⠉⠁

# 08 / shared commands
# Load aliases and functions after prompt and framework setup.

if [[ -r "$HOME/.config/shell/interactive.bash" ]]; then
	# shellcheck source=/dev/null
	source "$HOME/.config/shell/interactive.bash"
fi
