#!/usr/bin/env -S uv run --no-project --script
# /// script
# requires-python = "==3.15.*"
# dependencies = ["tomlkit==0.15.2"]
# ///

import argparse
import json
import os
import stat
import sys
import tempfile
from collections.abc import Mapping, MutableMapping
from pathlib import Path
from typing import cast

import tomlkit
from tomlkit.exceptions import TOMLKitError


def update_options(path: Path, values: dict[str, str]) -> None:
    try:
        with path.open(encoding="utf-8", newline="") as current:
            config = tomlkit.load(current)
            mode = stat.S_IMODE(os.fstat(current.fileno()).st_mode)
    except FileNotFoundError:
        config = tomlkit.document()
        mode = 0o600

    if "options" not in config:
        config["options"] = tomlkit.table()
    table: object = config["options"]
    if not isinstance(table, MutableMapping):
        raise TypeError(f"{path}: expected an options table")
    options = cast("MutableMapping[str, object]", table)

    changes = {k: v for k, v in values.items() if options.get(k) != v}
    if not changes:
        return
    options.update(changes)

    # Publish a complete file in the same directory without changing its mode
    with tempfile.TemporaryDirectory(
        prefix=".dotfiles-write-", dir=path.parent
    ) as stage:
        staged = Path(stage) / path.name
        with staged.open("w", encoding="utf-8", newline="") as file:
            tomlkit.dump(config, file)
            file.flush()
            os.fchmod(file.fileno(), mode)
            os.fsync(file.fileno())
        staged.replace(path)


def _policy_options(policy: Mapping[str, object], name: str) -> dict[str, str]:
    section = policy.get(name)
    if not isinstance(section, dict) or not all(
        isinstance(value, str) for value in section.values()
    ):
        raise TypeError(f"{name!r} policy must map keys to strings")
    return cast("dict[str, str]", section)


def rustdesk() -> None:
    configured = os.environ.get("DOTFILES_RUSTDESK_OPTIONS")
    source = (
        Path(configured)
        if configured
        else Path(__file__).resolve().parents[2] / "data/rustdesk/options.json"
    )
    policy: object = json.loads(source.read_text(encoding="utf-8"))
    if not isinstance(policy, dict):
        raise TypeError(f"{source}: expected an options policy object")

    home = Path.home()
    macos = sys.platform == "darwin"
    values = _policy_options(policy, "common")
    if macos:
        directory = home / "Library/Preferences/com.carriez.RustDesk"
    else:
        config_home = os.environ.get("XDG_CONFIG_HOME") or home / ".config"
        directory = Path(config_home) / "rustdesk"
        values |= _policy_options(policy, "linux")
    directory.mkdir(parents=True, exist_ok=True)
    update_options(directory / "RustDesk2.toml", values)

    target = Path("/Applications/RustDesk.app/Contents/MacOS/RustDesk")
    if macos and target.exists():
        link = home / ".local/bin/rustdesk"
        if not (link.is_symlink() and link.readlink() == target):
            link.parent.mkdir(parents=True, exist_ok=True)
            link.unlink(missing_ok=True)
            link.symlink_to(target)


def main() -> None:
    if sys.version_info[:2] != (3, 15):
        raise SystemExit("dotfiles-applications requires Python 3.15")
    parser = argparse.ArgumentParser(
        prog="dotfiles-applications",
        description="Reconcile application preferences",
        suggest_on_error=True,
    )
    parser.add_argument("application", choices=("rustdesk",))
    parser.parse_args()
    try:
        rustdesk()
    except (OSError, TypeError, ValueError, TOMLKitError) as error:
        parser.exit(1, f"rustdesk: {error}\n")


if __name__ == "__main__":
    main()
