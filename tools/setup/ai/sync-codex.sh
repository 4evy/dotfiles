#!/bin/bash
set -euo pipefail

# ChatGPT sync runs after activation and plugin add always re-enables its target
if [[ ${1-} == plugin && ${2-} == add && -n ${3-} ]]; then
	config=${BASH_SOURCE[0]%/*}/../../../home/data/codex/config.json
	enabled=$(jq -r --arg id "$3" '.plugins[$id].enabled' "$config")
	[[ $enabled != false ]] || exit 0
fi

export CODEX_CLI_PATH=$DOTFILES_CODEX_CLI
exec "$CODEX_CLI_PATH" "$@"
