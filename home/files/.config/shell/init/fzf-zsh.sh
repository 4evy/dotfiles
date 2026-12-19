#!/usr/bin/env bash
# shellcheck shell=bash
set -euo pipefail

fzf --zsh | sed \
	-e '/^### completion\.zsh ###$/,$d' \
	-e '/^  eval \$__fzf_key_bindings_options$/i\
  __fzf_key_bindings_options=${__fzf_key_bindings_options/ zle on/}\
  __fzf_key_bindings_options=${__fzf_key_bindings_options/ zle off/}'
