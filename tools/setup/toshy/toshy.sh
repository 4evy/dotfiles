#!/usr/bin/env bash
# shellcheck shell=bash
set -euo pipefail

if [[ $# == 1 && ($1 == -h || $1 == --help) ]]; then
	echo 'Usage: toshy.sh'
	exit 0
fi
if (($#)); then
	echo 'Usage: toshy.sh' >&2
	exit 1
fi

root=$(CDPATH='' cd -- "$(dirname -- "$0")/../../.." && pwd)
state=${XDG_STATE_HOME:-$HOME/.local/state}/toshy
config=${XDG_CONFIG_HOME:-$HOME/.config}/toshy
runtime=$state/runtime
mkdir -p "$state"
if [[ ! -e /etc/NIXOS ]]; then
	nix build "$root#toshy-runtime" --out-link "$runtime"
fi
if ! revision=$(<"$runtime/share/toshy/source-revision") 2>/dev/null ||
	[[ -z $revision || $revision == unknown ]]; then
	echo "Rebuild NixOS before provisioning Toshy's user files" >&2
	exit 1
fi

install_user_files() (
	checkout=$(mktemp -d)
	trap 'rm -rf "$checkout"' EXIT
	cp -R "$runtime/share/toshy/source/." "$checkout/"
	chmod -R u+w "$checkout"
	cd "$checkout"
	TOSHY_RUNTIME_DIR=$runtime "$runtime/bin/python" - <<'PY'
import builtins
import pathlib
import runpy
import sys


def automated_input(prompt=""):
    text = str(prompt)
    folded = text.casefold()
    answer = "YES" if "barebones" in folded and 'enter "yes" to proceed' in folded else ""
    print(text + answer, flush=True)
    return answer


source = pathlib.Path("setup_toshy.py").resolve()
sys.path.insert(0, str(source.parent))
builtins.input = automated_input
sys.argv = [str(source), "install-user-files", "--barebones-config"]
runpy.run_path(str(source), run_name="__main__")
PY
)

stamp=$state/installed-revision
if [[ ${TOSHY_RUN_INSTALLER-} == 1 || ! -f $config/toshy_config.py || ! -f $stamp || $(<"$stamp") != "$revision" ]]; then
	install_user_files
	printf '%s\n' "$revision" >"$stamp"
fi

systemctl --user daemon-reload
changes=$("$root/tools/setup/toshy/config.py" "$runtime" "$config")
if [[ $changes == changed ]]; then
	systemctl --user restart toshy-config.service
fi
systemctl --user disable --now toshy-tray.service 2>/dev/null || :
# Starting the oneshot would restart a healthy remapper and discard held keys
systemctl --user start toshy-config.service toshy-kanata-device.path

for entry in "$HOME"/{.local/share/applications,.config/autostart}/{Toshy_Tray,app.toshy.preferences}.desktop; do
	if [[ -f $entry ]] && ! grep -Fq 'NoDisplay=true' "$entry"; then
		sed -i --follow-symlinks '/^\[Desktop Entry\]$/a NoDisplay=true' "$entry"
	fi
done

systemctl is-active --quiet kanata-main.service
systemctl --user is-active --quiet toshy-config.service
if [[ $(readlink /run/kanata-main/main) != /dev/input/event* ]]; then
	echo 'Kanata has not published its virtual input device' >&2
	exit 1
fi
