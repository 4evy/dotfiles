#!/usr/bin/env bash
# shellcheck shell=bash

# ChatGPT modifies copied plugin manifests, so its source must be writable
if [[ -z ${CODEX_ELECTRON_BUNDLED_PLUGINS_RESOURCES_PATH:-} ]]; then
	chatgpt_resources="${XDG_CACHE_HOME:-$HOME/.cache}/chatgpt/bundled-plugins/@package@"
	if [[ ! -d $chatgpt_resources ]]; then
		(
			@coreutils@/mkdir -p "${chatgpt_resources%/*}" || exit
			chatgpt_staging=$(@coreutils@/mktemp -d "$chatgpt_resources.XXXXXX") || exit
			trap '[[ ! -d $chatgpt_staging ]] || @coreutils@/rm -rf -- "$chatgpt_staging"' EXIT
			@coreutils@/cp -R --reflink=auto --no-preserve=mode \
				@resources@/plugins @resources@/plugin-signatures "$chatgpt_staging/" &&
				@coreutils@/mv -T --update=none -- "$chatgpt_staging" "$chatgpt_resources" &&
				[[ -d $chatgpt_resources ]]
		) || return
	fi
	export CODEX_ELECTRON_BUNDLED_PLUGINS_RESOURCES_PATH="$chatgpt_resources"
	unset chatgpt_resources
fi
