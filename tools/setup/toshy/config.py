#!/usr/bin/env nix
#! nix shell nixpkgs#python315 --command python3.15
# /// script
# requires-python = "==3.15.*"
# dependencies = []
# ///

import re
import sys
from pathlib import Path
from tempfile import TemporaryDirectory

policy = Path(__file__).resolve().parents[3] / "packages/toshy/user"
runtime, directory = map(Path, sys.argv[1:])
config = directory / "toshy_config.py"
upstream = runtime / "share/toshy/source/default-toshy-config/toshy_config_barebones.py"
marker = re.compile(
    r"(^###  SLICE_MARK_START: (\w+)  ###[^\n]*\n)(.*?)(^###  SLICE_MARK_END: \2  ###[^\n]*$)",
    re.MULTILINE | re.DOTALL,
)
slices = {p.stem: p.read_text().strip() for p in (policy / "slices").glob("*.py")}
if not slices:
    sys.exit(f"No Toshy slice files found in {policy / 'slices'}")

# Always restore the API slice from the installed Toshy version
api = "keymapper_api"
if api in slices:
    sys.exit(f"Slice {api} cannot be both reset and dotfiles-managed")
for match in marker.finditer(upstream.read_text()):
    if match[2] == api:
        slices[api] = match[3].strip()
        break
else:
    sys.exit(f"Upstream config is missing Toshy slice: {api}")

missing = set(slices)


def replace(match):
    start, name, _, end = match.groups()
    if name not in slices:
        return match[0]
    missing.discard(name)
    return f"{start}\n{slices[name]}\n\n{end}"


current = config.read_text(newline="")
merged = marker.sub(replace, current.replace("\r\n", "\n").replace("\r", "\n"))
if missing:
    sys.exit(f"Config is missing Toshy slice marker(s): {', '.join(sorted(missing))}")
compile(merged, str(config), "exec")

classes = directory / "app-classes.toml"
content = (policy / classes.name).read_bytes()
changed = not classes.exists() or classes.read_bytes() != content
if changed:
    with TemporaryDirectory(dir=directory) as staging:
        temporary = Path(staging) / classes.name
        temporary.write_bytes(content)
        temporary.chmod(0o644)
        temporary.replace(classes)
elif classes.stat().st_mode & 0o7777 != 0o644:
    classes.chmod(0o644)
    changed = True
if current != merged:
    config.write_text(merged)
    changed = True
if changed:
    print("changed")
