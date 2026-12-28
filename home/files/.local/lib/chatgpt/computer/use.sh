#!/usr/bin/env bash
# shellcheck shell=bash
set -euo pipefail

export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
export DBUS_SESSION_BUS_ADDRESS="${DBUS_SESSION_BUS_ADDRESS:-unix:path=$XDG_RUNTIME_DIR/bus}"

# MCP launches omit the display environment. Import only these keys and
# shell-quote each value from JSON so paths keep spaces and literal quotes
session_exports=$(
	systemctl --user --output=json show-environment |
		jq -r 'to_entries[] | select(.key == "DISPLAY" or .key == "XAUTHORITY" or .key == "WAYLAND_DISPLAY")
			| @sh "export \(.key)=\(.value)"'
)
eval "$session_exports"

profile="${XDG_STATE_HOME:-$HOME/.local/state}/hjem/standalone/current-profile"
exec "$profile/lib/chatgpt/resources/cua_node/bin/node_repl" \
	--disable-sandbox "$@"
