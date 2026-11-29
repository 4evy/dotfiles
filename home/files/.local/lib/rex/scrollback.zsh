#!/bin/zsh
# .zshenv loads the shared environment so hx uses the normal workstation PATH
set -u

scrollback_file=$1
scrollback_source=$2
scrollback_module=$3

cleanup() {
  rm -f -- "$scrollback_file"
  rmdir -- "${scrollback_file:h}"
  # Restore only when the editor still has focus and its source still exists
  "$REX_BIN_DIR/rex" --autostart=false do --session "$REX_BLOCK" \
    "$scrollback_module" restore_focus=true editor="$REX_BLOCK" \
    source="$scrollback_source" >/dev/null
}

trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 143' TERM

hx "$scrollback_file"
