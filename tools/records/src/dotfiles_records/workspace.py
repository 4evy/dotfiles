"""Import, export and edit protected workspaces outside the checkout."""

import os
import re
import shutil
import stat
import sys
import tempfile
from collections.abc import Set
from pathlib import Path

from . import require
from .codec import JsonObject, JsonValue, encode, read_object
from .files import absolute, edit, mode, read_text, write_private
from .model import COLLECTION, Record, validate
from .vault import Vault

WORKSPACE_FORMAT: JsonObject = {"collections": [COLLECTION], "version": 1}


def workspace(vault: Vault, path: str | Path, *, unpack: bool = False) -> Path:
    path = absolute(path)
    bits = mode(path)
    if unpack and not bits:
        require(stat.S_ISDIR(mode(path.parent)), f"workspace parent does not exist: {path.parent}")
        root = path.parent.resolve(strict=True) / path.name
    else:
        require(not stat.S_ISLNK(bits), f"workspace must not be a symlink: {path}")
        require(stat.S_ISDIR(bits), f"workspace is not a directory: {path}")
        if unpack:
            require(not any(path.iterdir()), f"workspace must be an empty directory: {path}")
        root = path.resolve(strict=True)
    require(
        not root.is_relative_to(vault.repo),
        "plaintext workspaces must be outside the repository",
    )
    require(not bits & 0o077, "workspace permissions must not grant group or other access")
    return root


def write_workspace(root: Path, items: list[Record]) -> None:
    write_private(root / "format.json", encode(WORKSPACE_FORMAT, pretty=True) + "\n")
    collection = root / COLLECTION
    collection.mkdir(0o700)
    for i, item in enumerate(items):
        directory = collection / f"{i:03}"
        directory.mkdir(0o700)
        write_private(directory / "metadata.json", encode(item.metadata(), pretty=True) + "\n")
        write_private(directory / "body", item.body)


def unpack(vault: Vault, path: str | Path) -> None:
    root = workspace(vault, path, unpack=True)
    created = not mode(root)
    items = vault.decrypt()
    if created:
        root.mkdir(0o700)
    else:
        workspace(vault, root, unpack=True)
    try:
        write_workspace(root, items)
        print(f"unpacked {len(items)} records into {root}", flush=True)
    except BaseException:
        if created:
            shutil.rmtree(root)
        elif any(root.iterdir()):
            print(f"records: protected workspace retained at {root}", file=sys.stderr)
        raise


def entries(directory: Path, expected: Set[str]) -> None:
    require(
        set(os.listdir(directory)) == expected,
        f"unexpected files in protected workspace: {directory}",
    )


def read_workspace(vault: Vault, path: str | Path) -> list[Record]:
    root = workspace(vault, path)
    entries(root, {"format.json", COLLECTION})
    header = read_object(root / "format.json", "workspace format")
    require(
        header == WORKSPACE_FORMAT and not isinstance(header["version"], bool),
        "unsupported workspace format",
    )
    collection = root / COLLECTION
    require(stat.S_ISDIR(mode(collection)), f"missing collection directory: {COLLECTION}")
    items: list[JsonValue] = []
    for i in range(len(os.listdir(collection))):
        directory = collection / f"{i:03}"
        require(
            stat.S_ISDIR(mode(directory)),
            f"{COLLECTION} record directories must be contiguous and zero-padded",
        )
        entries(directory, {"metadata.json", "body"})
        label = f"{COLLECTION} record {i:03}"
        item = read_object(directory / "metadata.json", f"{label} metadata")
        item["body"] = read_text(
            directory / "body", f"{label} body", f"{label} body must be a regular file"
        )
        items.append(item)
    return validate(items)


def pack(vault: Vault, path: str | Path) -> None:
    items = read_workspace(vault, path)
    if items == vault.decrypt():
        print("records unchanged")
    else:
        vault.pack(items)


def edit_workspace(vault: Vault, collection: str, index: str) -> None:
    require(collection or not index, "an index requires a collection")
    require(collection in ("", COLLECTION), f"unknown collection: {collection}")
    if index:
        invalid = "record index must be a non-negative integer"
        require(re.fullmatch(r"[+-]?[0-9]+", index), invalid)
        digits = index.lstrip("+-0") or "0"
        require(len(digits) <= 19 and int(digits) < 2**63, invalid)
        require(not index.startswith("-") or digits == "0", invalid)
        index = digits.zfill(3)
    root = Path(tempfile.mkdtemp(prefix="dotfiles-records-"))
    try:
        root = workspace(vault, root)
        write_workspace(root, vault.decrypt())
        target = root / collection / index
        require(stat.S_ISDIR(mode(target)), "record does not exist")
        print(f"editing protected workspace {root}", flush=True)
        edit(target)
        pack(vault, root)
    except BaseException:
        print(f"records: protected workspace retained at {root}", file=sys.stderr)
        raise
    shutil.rmtree(root)
