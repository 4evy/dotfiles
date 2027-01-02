#!/usr/bin/env nix
#! nix shell nixpkgs#python315 --command python3.15
# /// script
# requires-python = "==3.15.*"
# dependencies = []
# ///

"""Format stylesheets while preserving the palette generator's placeholders"""

import argparse
import re
import subprocess
from pathlib import Path

PLACEHOLDER = re.compile(r"\$\{\w+\}|@[A-Z][A-Z0-9_]*@")


def format_template(formatter: str, path: Path) -> None:
    original = path.read_text(encoding="utf-8")
    placeholders: dict[str, str] = {}

    def protect(match: re.Match[str]) -> str:
        token = f"TREEFMT_PLACEHOLDER_{len(placeholders)}__"
        if match[0] == "${legacy}":
            token = f"/* {token} */"
        placeholders[token] = match[0]
        return token

    protected = PLACEHOLDER.sub(protect, original)
    parser_path = path.with_suffix("") if path.suffix == ".in" else path
    formatted = subprocess.run(
        [formatter, "--stdin-filepath", parser_path],
        input=protected,
        encoding="utf-8",
        stdout=subprocess.PIPE,
        check=True,
    ).stdout
    for token, placeholder in placeholders.items():
        if formatted.count(token) != 1:
            raise ValueError(f"formatter changed a placeholder in {path}")
        formatted = formatted.replace(token, placeholder)
    if formatted != original:
        path.write_text(formatted, encoding="utf-8")


class Arguments(argparse.Namespace):
    formatter: str
    paths: list[Path]


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("formatter")
    parser.add_argument("paths", nargs="*", type=Path)
    args = parser.parse_args(namespace=Arguments())
    for path in args.paths:
        format_template(args.formatter, path)


if __name__ == "__main__":
    main()
