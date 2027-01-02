#!/usr/bin/env -S uv run --no-project --script
# /// script
# requires-python = "==3.15.*"
# dependencies = []
# ///

import re
import sys
from collections.abc import Iterable
from pathlib import Path
from typing import Never
from xml.parsers import expat

PLACEHOLDER = re.compile(rb"@[A-Za-z_][A-Za-z0-9_]*@")


def reject_entity(*_: object) -> Never:
    raise ValueError("XML entity declarations are forbidden")


def validate(path: Path) -> None:
    parser = expat.ParserCreate(namespace_separator=" ")
    parser.EntityDeclHandler = reject_entity
    with path.open("rb") as source:
        if path.suffix == ".in":
            parser.Parse(PLACEHOLDER.sub(b"template_value", source.read()), True)
        else:
            parser.ParseFile(source)


def main(paths: Iterable[Path]) -> int:
    status = 0
    for path in paths:
        try:
            validate(path)
        except (OSError, ValueError, expat.ExpatError) as error:
            print(f"{path}: {error}", file=sys.stderr)
            status = 1
    return status


if __name__ == "__main__":
    sys.exit(main(map(Path, sys.argv[1:])))
