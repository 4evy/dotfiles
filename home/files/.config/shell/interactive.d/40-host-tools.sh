#!/usr/bin/env bash
# shellcheck shell=bash
# shellcheck disable=SC2154
#              ⢀⣠⢤⠤⡤⢤⣀
#            ⣠⠾⡙⢌⠢⡑⢌⠢⡙⢝⢦⡀
#           ⣰⠣⡑⠈ ⠑⢌⠢⠑⠈⠢⡑⢷⡀                 ⡖⠒⠒⠒⠒⠒⠒⠒⠒⠒⠒⡆                     ⢀⡠⠤⣶⡆
#          ⣰⠣⡑⠄⢰⡆⠈⠢⡁ ⣶ ⢌⠢⣱⡀           ⢀⡴⠒⠒⠒⡇  ⣠⡴⢾⢲⢤⡀  ⡗⠒⠒⠲⣄                 ⢸⢣⠾⢼
#         ⢀⡧⡑⢌⠢ ⢀⣀⠥⢌⣀ ⢀⠢⡑⢌⣇     ⢰⣳⠦⠤⠤⠴⠋    ⡇ ⢠⠯⡷⡛⠷⣏⢧  ⡇   ⠈⠳⠤⠤⠤⢶⣳           ⣿⢿⡾⠛⠒⣲⣤
#         ⢸⡑⢌⠢⡑⠘⠯⣀ ⢀⡨⠟⠢⡑⢌⠢⣹           ⣠⠞⠉⠉⠉⡇ ⠸⣏⣧⡐⣨⡏⡿  ⡏⠉⠉⠙⢦⡀          ⢠⠴⠒⠒⠒⠢⠴⠁ ⢠⠋⠁
#         ⢸⢌⣾⡑⣀  ⢨⣷⣯  ⢀⣈⢺⣕⢼     ⠸⠽⠓⠒⠒⠚⠁⢀⣀⣀⣀⡇  ⠻⢧⣹⣱⠽⠃  ⣇⣀⣀⣀ ⠙⠒⠒⠒⠻⠽    ⢰⠃⡄       ⠸⣄
#         ⢸⠮⡹⢾⠓⠒⠒⢻⣷⣿⠓⠒⠒⢳⡻⣌⢾     ⢀⣄⡀  ⢀⡴⠋   ⣇⣀⣀⣀⣀⣈⣀⣀⣀⣀⣀⡇  ⠈⠳⣄   ⣀⣄    ⡏⢸⠁        ⠈⠉⡇
#        ⣰⠻⡗⣏⢺    ⠉⠁   ⢸⢌⡧⡟⢷⡀   ⠘⠚⠉⠉⠉⠉                     ⠈⠉⠉⠉⠙⠚    ⡇⢻           ⡇
#       ⣴⠣⣑⣿⡧⡹⡄        ⣼⠢⣷⣏⡢⡱⡄                                       ⢹⣻⣆         ⢀⡇
#      ⠚⠚⠉⠁ ⢳⣌⠳⡄      ⣴⠣⣱⠃ ⠉⠙⠚⠂                                       ⢿⡝⠂       ⢀⡞
#        ⣀⡤⠤⠤⠵⢵⢼⣂⡀  ⣀⣾⢦⠵⠥⠤⠤⣄⡀                                          ⠙⠲⠤⠤⠤⠤⠤⠤⠔⠋
#      ⢠⡋ ⢰ ⢰  ⡟⠻⢽⠦⢵⠽⠚⡇ ⢰ ⢰ ⠈⣣
#       ⠙⠢⠼⣄⣘⣀⡤⠧⠖⠋ ⠈⠓⠦⠧⣄⣘⣀⡼⠤⠚⠁

# B1 / Codex wrapper
# Reset focus reporting around Codex and optional debuggers

cx() {
	local cmd_status=0

	_dotfiles_disable_terminal_focus_reporting
	command env -u NO_COLOR COLORTERM=truecolor codex \
		--dangerously-bypass-approvals-and-sandbox \
		-c 'tui.theme="catppuccin-custom-dark"' "$@" || cmd_status=$?
	_dotfiles_disable_terminal_focus_reporting

	return "$cmd_status"
}

cxg() (
	local -a codex_args
	case "${1:-}" in
		-h | --help | -V | --version | help)
			cx "$@"
			exit "$?"
			;;
	esac

	codex_args=()
	if command -v ghidra-ai-mcp-ghidra >/dev/null 2>&1; then
		codex_args+=(-c mcp_servers.ghidra.enabled=true)
	fi
	if command -v lldb-mcp-launcher >/dev/null 2>&1; then
		codex_args+=(-c mcp_servers.lldb.enabled=true)
	fi
	cx "${codex_args[@]}" "$@"
)
