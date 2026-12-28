#!/usr/bin/env bash
# shellcheck shell=bash
#                                                                       ⢯⣭⠇
#                                                                   ⢀⡤⣶⡮⢽⢿⠭⣶⡦⣄
#                                                                  ⡴⡿⠏⠁ ⣸⣹⡀ ⠉⠿⡷⡄
#         ⢀⣀⣀⣀⣀⣀⣀⣀⣀                                               ⡸⡿⠁   ⡇⢌⡇   ⠹⡿⡀
#         ⢸       ⠈⢣⡀                                            ⠤⣷⣗⣒⣚⠋⠙⣻⣾⡋⢍⢹⣒⣖⣷⡧⠄
#         ⢸ ⢰⠒⠒⠒⠒⠒⠒⠒⠛⠛⠛⠛⠛⠛⠛⠛⠛⡏⠉⢹                                  ⢣⣧ ⠈⠉⠉⡯⠈⡏⠉⠉⣰⣯⣧⠃
#         ⢸ ⠈⢰⠉⠉⠉⠉⠉⠉⠉⠉⠉⠉⠉⠉⠉⠉⠉⠉⠉⢹⠉⢩⠇                               ⠈⢯⣧⡄  ⢳⢰⠃⣠⣾⣿⣯⠏
#         ⢸ ⢠⠇        ⢰⣇       ⢸ ⡜                                  ⠙⠯⣷⡦⢼⣼⠤⣿⡯⠟⠁
#         ⢸ ⡞       ⠐⠛⢯⡼⠛⠃     ⢸⢰⠁                                     ⠈⠉⠏⠉
#         ⢸⡸          ⠘⠃       ⢸⡏
#         ⠸⣧⣤⣤⣤⣤⣤⣤⣤⣤⣤⣤⣤⣤⣤⣤⣤⣤⣤⣤⣤⡼
#
#                                          ⣀⣀⣀⣀⣀⣀⣀⣀⡀
#                                          ⡇       ⠙⣄
#                                          ⡇ ⡖⠒⠒⠒⠒⠒⠒⠚⠛⠛⠛⠛⠛⠛⠛⠛⢻⠉⠉⡇
#                                          ⡇ ⠁⡎⠉⠉⠉⠉⠉⠉⠉⠉⠉⠉⠉⠉⠉⠉⠉⠉⠉⡏⠉⡽
#                                          ⡇ ⡼                  ⡇⢠⠃
#                                          ⡇⢰⠃                  ⡇⡎
#                                          ⣇⠇  ⠐⠒⠒⠒⠒⠒⠒⠒⠒⠒⠒⠒⠒⠂   ⣿⠁
#                                          ⢿⣤⣤⣤⣤⣤⣤⣤⣤⣤⣤⣤⣤⣤⣤⣤⣤⣤⣤⣤⣤⠇

# C2 / yazi
# Follow the directory selected by yazi when it exits.

yy() {
	local tmp cwd='' cmd_status=0

	tmp="$(mktemp "${TMPDIR:-/tmp}/yazi-cwd.XXXXXX")" || return
	command yazi --cwd-file="$tmp" "$@" || cmd_status=$?
	# Read through EOF without stripping newlines that belong to the directory
	IFS= read -r -d '' cwd <"$tmp" || true
	rm -f -- "$tmp"
	((cmd_status == 0)) || return "$cmd_status"

	if [[ -n "$cwd" && "$cwd" != "$PWD" ]]; then
		builtin cd -- "$cwd" || return
	fi
}

# C3 / Python via uv
# Let uv discover active and parent environments or request explicit creation

python() { uv run python "$@"; }
python3() { uv run python3 "$@"; }
pip() { uv pip "$@"; }
pip3() { pip "$@"; }
