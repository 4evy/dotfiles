"""Materialize native paths and reconcile edits across copies of each body."""

import os
import stat
from collections.abc import Iterator
from contextlib import ExitStack
from dataclasses import dataclass, field
from pathlib import Path

import msgspec

from . import RecordsError, require
from .codec import JsonObject, encode, read_object
from .files import (
    absolute,
    directories,
    disjoint,
    edit,
    mode,
    read_text,
    replace,
    write_private,
)
from .ignore import IgnoreBlock, exclude, git_excludes, search_overlay, utf16
from .model import COLLECTION, Record, Variant
from .vault import Vault

MARKER: JsonObject = {"version": 2}


@dataclass
class Source:
    path: Path
    target: str
    record: Record
    index: int
    variant: int | None = None
    # Captured by merge_edits before any copies can be synchronized
    observed: str = field(init=False, repr=False, compare=False)

    @property
    def entry(self) -> Record | Variant:
        return self.record if self.variant is None else self.record.variants[self.variant]

    def matches(self, body: str) -> bool:
        return stat.S_ISREG(mode(self.path)) and self.path.read_bytes() == body.encode()

    def verify(self, vault: Vault, body: str) -> None:
        directories(self.path.parent, "plaintext")
        if not self.matches(body):
            raise RecordsError(
                f"refusing to remove unverified plaintext record: {vault.relative(self.path)}"
            )


def sources(vault: Vault, items: list[Record]) -> Iterator[Source]:
    for i, item in enumerate(items):
        for target in item.paths:
            yield Source(vault.source / target, target, item, i)
        for j, _ in enumerate(item.variants):
            root = vault.source / ".variants" / COLLECTION / f"{i:03}" / f"{j:03}"
            for target in item.paths:
                yield Source(root / target, target, item, i, j)


def source_plan(vault: Vault, items: list[Record]) -> list[Source]:
    files = list(sources(vault, items))
    seen: set[Path] = set()
    for source in files:
        if source.path in seen:
            raise RecordsError(f"{COLLECTION} record {source.index:03} has a duplicate source path")
        seen.add(source.path)
    require(
        vault.marker != vault.ignore and seen.isdisjoint((vault.marker, vault.ignore)),
        "plaintext records must not overlap records metadata",
    )
    seen.update((vault.marker, vault.ignore))
    disjoint(seen, "plaintext")
    return files


def layout(vault: Vault) -> None:
    rows: list[tuple[str, str, str, str, str]] = []
    for source in sources(vault, vault.decrypt()):
        name = f"{COLLECTION}/{source.index:03}"
        if source.variant is None:
            item = source.record
            systems = ",".join(item.systems) or "all"
            attributes = (
                ("private", item.private),
                ("executable", item.executable),
                ("render", item.render),
            )
            flags = ",".join(key for key, enabled in attributes if enabled) or "-"
        else:
            variant = source.record.variants[source.variant]
            name += f".{source.variant:03}"
            systems = variant.system
            flags = "variant,host-specific" if variant.hostname is not msgspec.UNSET else "variant"
        rows.append((name, systems, flags, source.target, vault.relative(source.path)))
    if not rows:
        return
    widths = [max(len(utf16(row[i])) for row in rows) for i in range(4)]
    for row in rows:
        for cell, width in zip(row, widths):
            print(cell, end=" " * (2 + (width - len(utf16(cell))) // 2))
        print(row[-1])


def require_marker(vault: Vault) -> None:
    directories(vault.marker.parent, "plaintext")
    require(
        stat.S_ISREG(mode(vault.marker)),
        "records are not unpacked, run `just records unpack` first",
    )
    require(read_object(vault.marker, "records marker") == MARKER, "unsupported records marker")


def unpack(vault: Vault) -> list[Source]:
    files = source_plan(vault, vault.decrypt())
    conflicts: list[str] = []
    for source in files:
        directories(source.path.parent, "plaintext")
        if mode(source.path) and not source.matches(source.entry.body):
            conflicts.append(vault.relative(source.path))
    require(
        not conflicts,
        "refusing to overwrite changed plaintext records: " + ", ".join(conflicts),
    )
    directories(vault.marker.parent, "plaintext")
    marker = mode(vault.marker)
    require(
        not marker or stat.S_ISREG(marker),
        f"records marker must be a regular file: {vault.marker}",
    )
    overlay = search_overlay(vault, files, unpack=True)
    git_excludes(vault, files, unpack=True)
    # Establish and verify exclusions before materializing any private content
    with ExitStack() as rollback:
        for source in files:
            path = source.path
            directories(path.parent, "plaintext", create=True)
            if not mode(path):
                write_private(path, source.entry.body, source.record.permissions)
                rollback.callback(path.unlink, missing_ok=True)
            else:
                require(
                    source.matches(source.entry.body),
                    "refusing to overwrite changed plaintext records",
                )
                path.chmod(source.record.permissions)
        replace(vault.ignore, overlay.updated)
        publish = replace if marker else write_private
        publish(vault.marker, encode(MARKER) + "\n")
        rollback.pop_all()
    print(f"unpacked {len(files)} plaintext files into {vault.source}", flush=True)
    return files


def merge_edits(vault: Vault, files: list[Source]) -> bool:
    # Each base or variant owns all its copies. Only agreeing edits can merge
    edits: dict[tuple[int, int | None], tuple[Record | Variant, str]] = {}
    for source in files:
        directories(source.path.parent, "plaintext")
        label = vault.relative(source.path)
        body = read_text(
            source.path, f"plaintext record {label}", f"missing plaintext record: {label}"
        )
        source.observed = source.entry.body
        if body != source.observed:
            key = source.index, source.variant
            _, source.observed = edits.setdefault(key, (source.entry, body))
            require(
                source.observed == body,
                f"plaintext copies for {COLLECTION} record {source.index:03} contain conflicting edits",
            )
    for entry, body in edits.values():
        entry.body = body
    return bool(edits)


def sync_copies(vault: Vault, files: list[Source]) -> None:
    # Never let a stale sibling look like a new edit after a failed pack
    for source in files:
        source.verify(vault, source.observed)
    for source in files:
        if source.observed != source.entry.body:
            source.verify(vault, source.observed)
            replace(source.path, source.entry.body, source.record.permissions)


def pack(vault: Vault) -> None:
    require_marker(vault)
    items = vault.decrypt()
    files = source_plan(vault, items)
    search_overlay(vault, files)
    if merge_edits(vault, files):
        vault.pack(items, before_publish=lambda: sync_copies(vault, files))
    else:
        print("records unchanged")
    for source in files:
        source.verify(vault, source.entry.body)
    overlay = search_overlay(vault, files)
    require_marker(vault)
    overlay.clear()
    paths = [s.path for s in files] + [vault.marker]
    for path in paths:
        path.unlink()
    for parent in {p.parent for p in paths}:
        while parent != vault.source and parent.is_relative_to(vault.source):
            if not stat.S_ISDIR(mode(parent)) or any(parent.iterdir()):
                break
            parent.rmdir()
            parent = parent.parent
    exclude_path = exclude(vault)
    if stat.S_ISREG(mode(exclude_path)):
        IgnoreBlock(exclude_path, "encrypted", []).clear()
    print(f"concealed {len(files)} plaintext files in the encrypted vault")


def edit_source(vault: Vault, target: str | None) -> None:
    files = unpack(vault)
    path = vault.source
    if target:
        candidate = absolute(target)
        if candidate.is_relative_to(vault.repo) and any(s.path == candidate for s in files):
            path = candidate
        else:
            normalized = target.removeprefix("~/")
            home = Path.home()
            if os.path.isabs(target) and candidate.is_relative_to(home):
                normalized = str(candidate.relative_to(home))
            require(any(s.target == normalized for s in files), f"unknown record path: {target}")
            path = vault.source / normalized
    edit(path)
    pack(vault)


def check(vault: Vault) -> list[Record]:
    items = vault.decrypt()
    if mode(vault.marker):
        require_marker(vault)
        files = source_plan(vault, items)
        git_excludes(vault, files)
        search_overlay(vault, files)
        require(
            not merge_edits(vault, files),
            "plaintext records differ from the encrypted vault, run `just records pack`",
        )
    return items
