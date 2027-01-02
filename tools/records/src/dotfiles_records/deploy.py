"""Render selected records and publish the runtime Hjem manifest."""

import os
import re
import socket
import stat
import sys
from pathlib import Path

import msgspec

from . import RecordsError, require
from .codec import encode, read_object
from .files import absolute, directories, disjoint, mode, replace
from .model import Record
from .vault import Vault

DEPLOY_VERSION = 3


class Link(msgspec.Struct, forbid_unknown_fields=True):
    type: str
    source: str
    target: str = ""


class Manifest(msgspec.Struct, forbid_unknown_fields=True):
    version: int | float
    files: list[Link] | None = None


def runtime_file(root: Path, path: Path) -> int:
    require(
        path != root and path.is_relative_to(root),
        "runtime record path escapes its root",
    )
    directories(path.parent, "runtime")
    bits = mode(path)
    require(
        not bits or stat.S_ISREG(bits),
        f"runtime record destination must be a regular file: {path}",
    )
    return bits


def previous_sources(manifest: Path) -> set[Path]:
    try:
        previous = msgspec.convert(
            read_object(manifest, "previous runtime records manifest"), Manifest
        )
    except RecordsError, msgspec.ValidationError:
        raise RecordsError("invalid previous runtime records manifest") from None
    require(
        previous.version == DEPLOY_VERSION,
        "unsupported previous runtime records manifest",
    )
    seen: set[Path] = set()
    for link in previous.files or ():
        source = link.source
        path = Path(source)
        require(
            link.type == "symlink"
            and "\0" not in source
            and source == str(absolute(source))
            and path != manifest
            and path not in seen,
            "invalid previous runtime records source",
        )
        seen.add(path)
    return seen


def runtime_body(item: Record, home: Path, host: str) -> str:
    body = item.body
    for variant in item.variants:
        if variant.system != sys.platform:
            continue
        if variant.hostname == host:
            body = variant.body
            break
        if variant.hostname is msgspec.UNSET:
            body = variant.body
    if item.render:
        values = {"@HOME@": str(home), "@HOSTNAME@": host}
        return re.sub("@HOME@|@HOSTNAME@", lambda m: values[m[0]], body)
    return body


def deploy(vault: Vault, directory: str | None) -> None:
    home, host = Path.home(), socket.gethostname()
    state = Path(os.getenv("XDG_STATE_HOME", home / ".local/state"))
    root = absolute(directory or state / "hjem/records")
    require(
        not root.is_relative_to("/nix/store") and not root.is_relative_to(vault.repo),
        "runtime records must stay outside the repository and Nix store",
    )
    manifest = root / ".manifest.json"
    files: dict[Path, tuple[str, int]] = {}
    links: list[Link] = []
    for item in vault.decrypt():
        if item.systems and sys.platform not in item.systems:
            continue
        body = runtime_body(item, home, host)
        for target in item.paths:
            path = root / target
            require(path != manifest, "runtime record destinations must not overlap")
            files[path] = body, item.permissions
            links.append(Link("symlink", str(path), str(home / target)))
    disjoint({manifest, *files}, "runtime")
    encoded = encode(Manifest(DEPLOY_VERSION, links)) + "\n"
    previous = previous_sources(manifest) if runtime_file(root, manifest) else set()
    for path in previous | files.keys():
        runtime_file(root, path)
    directories(root, "runtime", create=True, protect_from=root)
    for path, (body, bits) in files.items():
        directories(path.parent, "runtime", create=True, protect_from=root)
        runtime_file(root, path)
        replace(path, body, bits)
    for path in previous - files.keys():
        runtime_file(root, path)
        path.unlink(missing_ok=True)
    # Publish only after all replacements and nonrecursive pruning succeed
    runtime_file(root, manifest)
    replace(manifest, encoded)
    sys.stdout.write(encoded)
