#!/usr/bin/env bash
# shellcheck shell=bash
#                                                         ⣀⡠
#                                                       ⢠⡞⡽⠁
#                                                       ⡏⡂⡇
#                                                       ⡇⡂⠽⡄
#                                                       ⠹⣆⠅⡋⠶⡤⢤⡤
#                 ⢀⡤⠤⠤⠤⠤⠤⠤⠤⠤⠤⠤⠤⠤⠤⠤⠤⠤⣄                    ⠈⠓⠲⠵⠒⠋
#                ⠰⠯⠤⡤⠤⠤⠤⠤⠤⠤⠤⠤⠤⠤⠤⠤⠤⠤⡤⠬⠷
#                   ⢳ ⣆         ⢀⡆⢰⠃
#                   ⠈⢧⠸⡄⡄⡄⡄⡄⡄⡄⡄⡄⡼⢠⠏
#                    ⠈⢧⣳⡃⡇⡇⡇⡇⡇⡇⣳⣣⠏
#                      ⠳⣷⡁⡇⡇⡇⡇⣱⡷⠃
#                       ⠙⢷⡄⠃⠃⣴⠟⠁                       ⣀⡤⣴⣖⣒⣒⣒⣲⣤⣄⡀
#                        ⠈⠻⣴⡼⠋                      ⣠⣴⡿⣛⠉ ⡇   ⢠⠏⠙⠻⣗⣤⡀
#                         ⢠⣿⣧                     ⢀⢾⠟⣩⣞⠁  ⠉   ⠈   ⣠⠽⢿⢆
#                        ⣰⠏⢸⠈⢷⡀                  ⢠⣻⠋⡼⠁            ⠁ ⠈⢻⣣
#                      ⢀⣾⠏ ⢸ ⠈⢿⣆                ⢀⣯⠋⡻⠅     ⡤⠖⠋⠉⠓⠢⣄   ⣠⠤⢯⣇
#                     ⢠⢯⠃  ⣸⡀  ⢫⢧               ⢸⠈ ⡇     ⡼ ⣠⣤⡀  ⠈⢧    ⠸⣼
#                    ⢠⢯⠏  ⡆⡟⡇⡄ ⠈⢯⢧              ⢸  ⡇     ⠱⣀⣿⣿⡇   ⠈⡇ ⢀⣀⣀⣿
#                   ⢠⠏⡜ ⡀⡇⡇⡇⡇⡇⡇⡀⠘⡌⢧             ⢸⡀ ⠹⡀     ⠈⠉⠉    ⢠⠇  ⣼⣽⣽⡄
#                   ⡼ ⠁ ⠁⠁⠁⠁⠁⠁⠁⠁ ⠁⠸⡄             ⢧  ⠹⣄          ⣠⠎ ⣀⣠⢻⣾⢿⢣
#                 ⢀⡤⠧⠤⠤⠤⠤⠤⠤⠤⠤⠤⠤⠤⠤⠤⠤⠧⣄            ⠈⢦  ⠈⠓⠦⣀⡀   ⣀⡤⠞⠁   ⢹⢾⠯⢽⢸
#                ⠰⠯⠤⠤⠤⠤⠤⠤⠤⠤⠤⠤⠤⠤⠤⠤⠤⠤⠤⠬⠷             ⠳⣄    ⠉⠉⠉⢩⠁  ⠙⡆ ⢀⡼⣿⣭⣻⡎
#                                                   ⠈⠑⠦⣄⡀   ⡼   ⣀⡷⠖⠉ ⠹⣍⡽⠁
#                                                       ⠉⠙⠒⠒⠛⠒⠚⠉⠁

# 07 / prompt, picker, and history
# Prefer cached init scripts; generate them directly on a fresh install.
# Atuin provides bash-preexec; Starship must see it during initialization so
# both tools share one preexec/precmd framework instead of competing PS0 hooks.
_atuin_bin="$(_dotfiles_command_path atuin 2>/dev/null || true)"
if [[ -t 0 && -t 1 && -n "$_atuin_bin" ]]; then
	if [[ -r "$HOME/.cache/atuin/init.bash" ]]; then
		# shellcheck source=/dev/null
		source "$HOME/.cache/atuin/init.bash"
	else
		if _dotfiles_init="$("$_atuin_bin" init bash --disable-up-arrow)"; then
			eval "$_dotfiles_init"
		fi
		unset _dotfiles_init
	fi
	__atuin_search_cmd() (
		local -a search_args=("$@")
		local result_file cleanup status

		result_file="$(mktemp "${TMPDIR:-/tmp}/atuin-result.XXXXXX")" || exit 1
		# Bash 3.2 discards function locals before running the EXIT trap
		printf -v cleanup 'rm -f -- %q' "$result_file"
		# shellcheck disable=SC2064
		trap "$cleanup" EXIT
		ATUIN_SHELL=bash \
			ATUIN_LOG=error \
			ATUIN_QUERY=$READLINE_LINE \
			atuin search "${search_args[@]}" -i --result-file "$result_file" 1>&2
		status=$?
		cat -- "$result_file"
		exit "$status"
	)
fi
unset _atuin_bin

_starship_bin="$(_dotfiles_command_path starship 2>/dev/null || true)"
if [[ -n "$_starship_bin" && -r "$HOME/.cache/starship/init.bash" ]]; then
	# shellcheck source=/dev/null
	source "$HOME/.cache/starship/init.bash"
elif [[ -n "$_starship_bin" ]]; then
	if _dotfiles_init="$("$_starship_bin" init bash)"; then
		eval "$_dotfiles_init"
	fi
	unset _dotfiles_init
fi
unset _starship_bin
_fzf_bin="$(_dotfiles_command_path fzf 2>/dev/null || true)"
if [[ -n "$_fzf_bin" ]]; then
	if [[ -r "$HOME/.cache/fzf/init.bash" ]]; then
		# shellcheck source=/dev/null
		source "$HOME/.cache/fzf/init.bash"
	else
		if _dotfiles_init="$("$_fzf_bin" --bash)"; then
			eval "$_dotfiles_init"
		fi
		unset _dotfiles_init
	fi
fi
unset _fzf_bin
