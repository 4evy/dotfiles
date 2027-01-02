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

SLICE_MARKER = re.compile(
    r"(^###  SLICE_MARK_START: (\w+)  ###[^\n]*\n)(.*?)"
    r"(^###  SLICE_MARK_END: \2  ###[^\n]*$)",
    re.MULTILINE | re.DOTALL,
)


def read_slices(policy: Path, source: Path) -> dict[str, str]:
    slices = {p.stem: p.read_text().strip() for p in (policy / "slices").glob("*.py")}
    if not slices:
        sys.exit(f"No Toshy slice files found in {policy / 'slices'}")

    # Always restore the API slice from the installed Toshy version
    api = "keymapper_api"
    if api in slices:
        sys.exit(f"Slice {api} cannot be both reset and dotfiles-managed")
    template = "default-toshy-config/toshy_config_barebones.py"
    try:
        upstream = (source / "app" / template).read_text()
    except FileNotFoundError:
        # Older runtimes placed the template at the source root
        upstream = (source / template).read_text()
    for match in SLICE_MARKER.finditer(upstream):
        if match[2] == api:
            slices[api] = match[3].strip()
            return slices
    sys.exit(f"Upstream config is missing Toshy slice: {api}")


def merge_config(current: str, slices: dict[str, str]) -> str:
    missing = set(slices)

    def replace(match: re.Match[str]) -> str:
        name = match[2]
        if name not in slices:
            return match[0]
        missing.discard(name)
        return f"{match[1]}\n{slices[name]}\n\n{match[4]}"

    merged = SLICE_MARKER.sub(
        replace, current.replace("\r\n", "\n").replace("\r", "\n")
    )
    if missing:
        sys.exit(
            f"Config is missing Toshy slice marker(s): {', '.join(sorted(missing))}"
        )
    return merged


def sync_classes(policy: Path, directory: Path) -> bool:
    classes = directory / "app-classes.toml"
    content = (policy / classes.name).read_bytes()
    if not classes.exists() or classes.read_bytes() != content:
        with TemporaryDirectory(dir=directory) as staging:
            temporary = Path(staging) / classes.name
            temporary.write_bytes(content)
            temporary.chmod(0o644)
            temporary.replace(classes)
        return True
    if classes.stat().st_mode & 0o7777 != 0o644:
        classes.chmod(0o644)
        return True
    return False


def main() -> None:
    policy = Path(__file__).resolve().parents[3] / "packages/toshy/user"
    runtime, directory = map(Path, sys.argv[1:])
    config = directory / "toshy_config.py"
    slices = read_slices(policy, runtime / "share/toshy/source")
    current = config.read_text(newline="")
    merged = merge_config(current, slices)
    compile(merged, str(config), "exec")

    changed = sync_classes(policy, directory)
    if current != merged:
        config.write_text(merged)
        changed = True
    if changed:
        print("changed")


if __name__ == "__main__":
    main()
