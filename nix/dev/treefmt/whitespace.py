#!/usr/bin/env nix
#! nix shell nixpkgs#python315 --command python3.15
# /// script
# requires-python = "==3.15.*"
# dependencies = []
# ///

"""Normalize text whitespace, including formats without a syntax formatter"""

import sys
from collections.abc import Iterable
from pathlib import Path


def normalize(path: Path) -> None:
    original = path.read_bytes()
    if not original or b"\0" in original:
        return
    try:
        text = original.decode("utf-8")
    except UnicodeDecodeError:
        return
    text = text.replace("\r\n", "\n")
    if path.suffix != ".md":
        text = "\n".join(line.rstrip(" \t") for line in text.split("\n"))
    formatted = (text.rstrip("\n") + "\n").encode()
    if formatted != original:
        path.write_bytes(formatted)


def main(paths: Iterable[Path]) -> None:
    for path in paths:
        normalize(path)


if __name__ == "__main__":
    main(map(Path, sys.argv[1:]))
