#!/bin/sh
# shellcheck shell=sh
if ! command -v just-lsp >/dev/null 2>&1; then
	echo 'just-lsp is not installed or is missing from PATH' >&2
	exit 1
fi
if [ "$#" -gt 0 ]; then
	exec just-lsp "$@"
fi
exec bun "@HOME@/.local/lib/just/lsp.ts"
