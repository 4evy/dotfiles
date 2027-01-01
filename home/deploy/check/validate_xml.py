#!/usr/bin/env -S uv run --no-project --script
# /// script
# requires-python = ">=3.11"
# dependencies = []
# ///

import re
import sys
from pathlib import Path
from xml.parsers import expat


def reject_entity(*_):
    raise ValueError("XML entity declarations are forbidden")


failed = False
for path in map(Path, sys.argv[1:]):
    try:
        parser = expat.ParserCreate(namespace_separator=" ")
        parser.EntityDeclHandler = reject_entity
        with path.open("rb") as source:
            if path.suffix == ".in":
                rendered = re.sub(
                    rb"@[A-Za-z_][A-Za-z0-9_]*@", b"template_value", source.read()
                )
                parser.Parse(rendered, True)
            else:
                parser.ParseFile(source)
    except (OSError, ValueError, expat.ExpatError) as error:
        print(f"{path}: {error}", file=sys.stderr)
        failed = True

sys.exit(failed)
