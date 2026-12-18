#!/usr/bin/env nix
#! nix shell nixpkgs#python315 --command python3.15
# /// script
# requires-python = "==3.15.*"
# dependencies = []
# ///
"""Manage encrypted dotfile records."""

import argparse
import json
import os
import re
import shlex
import shutil
import signal
import socket
import stat
import subprocess
import sys
import tempfile
from contextlib import ExitStack, suppress
from dataclasses import dataclass
from pathlib import Path

COLLECTION = "t0"
WORKSPACE_FORMAT = {"collections": [COLLECTION], "version": 1}
MARKER = {"version": 2}
DEPLOY_VERSION = 3
VAULT = "secrets/records.yaml"
ITEMS = '["items"]'
FLAGS = ("private", "executable", "render")
SYSTEMS = ("darwin", "linux")


class RecordsError(Exception):
    """Only these diagnostics are safe to display for private data."""


def require(condition, message):
    if not condition:
        raise RecordsError(message)


def absolute(path):
    # Normalize dot segments, not symlinks: lstat must still see those
    return Path("/" + os.path.abspath(path).lstrip("/"))


def mode(path):
    try:
        return path.lstat().st_mode
    except FileNotFoundError:
        return 0


def directories(path, kind, *, create=False, protect_from=None):
    for directory in (*reversed(path.parents), path):
        bits = mode(directory)
        if not bits:
            if not create:
                break
            directory.mkdir(0o700)
        elif not stat.S_ISDIR(bits):
            raise RecordsError(
                f"{kind} record directories must not contain symlinks or non-directories"
            )
        if protect_from and directory.is_relative_to(protect_from):
            require(
                directory.resolve(strict=True) == directory,
                "runtime record directories must not contain symlinks",
            )
            directory.chmod(0o700)


def disjoint(paths, kind):
    for path in paths:
        if any(parent in paths for parent in path.parents):
            raise RecordsError(f"{kind} record destinations must not overlap")


def read_text(path, label, missing=None):
    require(stat.S_ISREG(mode(path)), missing or f"missing {label}")
    try:
        # Preserve CR, CRLF and BOMs exactly, including in edited bodies
        return path.read_bytes().decode("utf-8")
    except UnicodeDecodeError:
        raise RecordsError(f"{label} is not valid UTF-8") from None


def write_private(path, content, permissions=0o600, *, durable=False):
    try:
        fd = os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
        complete = False
        try:
            with os.fdopen(fd, "wb") as stream:
                stream.write(content.encode() if isinstance(content, str) else content)
                stream.flush()
                os.fchmod(fd, permissions & 0o777)
                if durable:
                    os.fsync(fd)
            complete = True
        finally:
            if not complete:
                path.unlink(missing_ok=True)
    except OSError:
        raise RecordsError(f"could not write private file: {path}") from None


def replace(path, content, permissions=0o600):
    try:
        with tempfile.TemporaryDirectory(
            dir=path.parent, prefix=".dotfiles-write-"
        ) as stage:
            temporary = Path(stage) / "file"
            write_private(temporary, content, permissions, durable=True)
            temporary.replace(path)
    except (OSError, RecordsError):
        raise RecordsError(f"could not replace file: {path}") from None


def unique_object(pairs):
    result = dict(pairs)
    if len(result) != len(pairs):
        raise ValueError
    return result


def reject_constant(_):
    raise ValueError


def check_unicode(value):
    # JSON escapes can introduce unpaired surrogates even in valid UTF-8
    if isinstance(value, str):
        if re.search(r"[\ud800-\udfff]", value):
            raise ValueError
    elif isinstance(value, list):
        for item in value:
            check_unicode(item)
    elif isinstance(value, dict):
        for key, item in value.items():
            check_unicode(key)
            check_unicode(item)


def parse_json(content, label):
    try:
        value = json.loads(
            content, object_pairs_hook=unique_object, parse_constant=reject_constant
        )
        check_unicode(value)
        return value
    except (ValueError, RecursionError):
        raise RecordsError(f"{label} is not valid UTF-8 JSON") from None


def read_object(path, label):
    value = parse_json(read_text(path, label), label)
    require(isinstance(value, dict), f"{label} must be an object")
    return value


def encode(value, *, pretty=False):
    return json.dumps(
        value,
        ensure_ascii=False,
        sort_keys=True,
        allow_nan=False,
        indent=2 if pretty else None,
        separators=None if pretty else (",", ":"),
    )


def validate_record(item, index):
    label = f"{COLLECTION} record {index:03}"

    def field(condition, path, constraint):
        if not condition:
            raise RecordsError(f"{label} invalid field /{path} ({constraint})")

    required = {"body", "paths", "systems", *FLAGS}
    field(
        isinstance(item, dict) and required <= item.keys() <= required | {"variants"},
        "",
        "strict_object",
    )
    field(isinstance(item["body"], str), "body", "string")
    for flag in FLAGS:
        field(isinstance(item[flag], bool), flag, "boolean")
    paths = item["paths"]
    field(isinstance(paths, list), "paths", "array")
    field(paths, "paths", "min_length")
    for i, path in enumerate(paths):
        field(isinstance(path, str), f"paths/{i}", "string")
        field(
            "\0" not in path and all(p not in ("", ".", "..") for p in path.split("/")),
            f"paths/{i}",
            "check",
        )
    field(len(set(paths)) == len(paths), "paths", "check")
    systems = item["systems"]
    field(isinstance(systems, list), "systems", "array")
    for i, system in enumerate(systems):
        field(system in SYSTEMS, f"systems/{i}", "picklist")
    field(len(set(systems)) == len(systems), "systems", "check")
    if "variants" not in item:
        return
    field(isinstance(item["variants"], list), "variants", "array")
    seen = set()
    for i, variant in enumerate(item["variants"]):
        key = f"variants/{i}"
        field(
            isinstance(variant, dict)
            and {"system", "body"} <= variant.keys() <= {"system", "body", "hostname"},
            key,
            "strict_object",
        )
        field(variant["system"] in SYSTEMS, f"{key}/system", "picklist")
        if "hostname" in variant:
            field(isinstance(variant["hostname"], str), f"{key}/hostname", "string")
            field(variant["hostname"], f"{key}/hostname", "min_length")
        field(isinstance(variant["body"], str), f"{key}/body", "string")
        selector = variant["system"], variant.get("hostname")
        require(selector not in seen, f"{label} has duplicate platform variants")
        seen.add(selector)


def validate(items):
    require(isinstance(items, list), f"{COLLECTION} manifest must be an array")
    targets = set()
    for i, item in enumerate(items):
        validate_record(item, i)
        require(
            targets.isdisjoint(item["paths"]),
            f"{COLLECTION} destinations must be unique",
        )
        targets.update(item["paths"])
    return items


def metadata(item):
    # An empty variant list and an omitted list represent the same record
    result = item.copy()
    del result["body"]
    if not result.get("variants"):
        result.pop("variants", None)
    return result


def equivalent(left, right):
    return len(left) == len(right) and all(
        a == b or (a["body"] == b["body"] and metadata(a) == metadata(b))
        for a, b in zip(left, right)
    )


def default_repository():
    for start in (
        Path.cwd(),
        Path(sys.executable).parent,
        Path(__file__).resolve().parent,
    ):
        for root in (start, *start.parents):
            with suppress(OSError):
                if stat.S_ISREG(mode(root / VAULT)) and stat.S_ISREG(
                    mode(root / ".sops.yaml")
                ):
                    return root
    return Path.cwd()


class Vault:
    def __init__(self):
        configured = os.getenv("RECORDS_REPOSITORY")
        try:
            root = default_repository() if configured is None else Path(configured)
            self.repo = root.resolve(strict=True)
        except (OSError, RuntimeError):
            raise RecordsError("resolve records repository failed") from None
        self.file = absolute(os.getenv("RECORDS_FILE", self.repo / VAULT))
        self.marker = absolute(
            os.getenv("RECORDS_MARKER", self.repo / ".records-unpacked")
        )
        self.source = absolute(os.getenv("RECORDS_SOURCE", self.repo / "home/records"))
        self.ignore = absolute(
            os.getenv("RECORDS_SEARCH_IGNORE", self.repo / ".ignore")
        )

    def relative(self, path):
        return os.path.relpath(path, self.repo)

    def sops(self, *args, data=None):
        env = os.environ.copy()
        config = self.repo / ".sops.yaml"
        helper = self.repo / "home/files/.local/lib/sops/sops.sh"
        with suppress(OSError):
            if not env.get("SOPS_CONFIG") and stat.S_ISREG(mode(config)):
                env["SOPS_CONFIG"] = str(config)
        with suppress(OSError):
            if sys.platform == "darwin" and not env.get("SOPS_AGE_KEY_CMD"):
                bits = mode(helper)
                if stat.S_ISREG(bits) and bits & 0o111:
                    env["SOPS_AGE_KEY_CMD"] = str(helper)
        # Keep the controlling terminal for key helpers, never echo SOPS errors
        try:
            return subprocess.run(
                [env.get("RECORDS_SOPS", "sops"), *args],
                env=env,
                check=True,
                input=data,
                stdin=subprocess.DEVNULL if data is None else None,
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
            ).stdout.decode("utf-8")
        except (OSError, subprocess.CalledProcessError, UnicodeError):
            raise RecordsError("sops command failed") from None

    def decrypt(self, path=None):
        output = self.sops(
            "decrypt",
            "--input-type",
            "yaml",
            "--output-type",
            "json",
            "--extract",
            ITEMS,
            path or self.file,
        )
        manifest = parse_json(output, "encrypted manifest")
        require(isinstance(manifest, dict), "encrypted manifest must be an object")
        require(
            COLLECTION in manifest,
            f"encrypted manifest is missing a collection ({COLLECTION})",
        )
        require(len(manifest) == 1, f"manifest must contain exactly {COLLECTION}")
        require(
            isinstance(manifest[COLLECTION], str),
            f"encrypted {COLLECTION} manifest must be a string",
        )
        return validate(parse_json(manifest[COLLECTION], "encrypted manifest"))

    def pack(self, items, *, sources=()):
        encoded = encode({COLLECTION: encode(items)}).encode()
        bits = mode(self.file)
        require(stat.S_ISREG(bits), "encrypted vault must be a regular file")
        with tempfile.TemporaryDirectory(
            dir=self.file.parent, prefix=self.file.name + ".sops."
        ) as stage:
            os.chmod(stage, 0o700)
            scratch = Path(stage) / "vault.yaml"
            write_private(scratch, self.file.read_bytes())
            self.sops(
                "--filename-override",
                self.file,
                "set",
                "--input-type",
                "yaml",
                "--output-type",
                "yaml",
                "--idempotent",
                "--value-stdin",
                scratch,
                ITEMS,
                data=encoded,
            )
            require(
                equivalent(self.decrypt(scratch), items),
                "encrypted vault did not round-trip",
            )
            # A retry compares every copy with the published vault. Never let
            # a stale sibling look like a new edit after a failed pack
            for source in sources:
                source.verify(self, source.observed)
            for source in sources:
                if source.observed != source.entry["body"]:
                    source.verify(self, source.observed)
                    replace(source.path, source.entry["body"], source.permissions)
            replace(self.file, scratch.read_bytes(), bits)
        print(f"packed {len(items)} records into the encrypted vault")

    def git(self, *args, data=None, allowed=(0,)):
        try:
            result = subprocess.run(
                ["git", "-C", self.repo, *args],
                check=False,
                input=data,
                stdin=subprocess.DEVNULL if data is None else None,
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
            )
        except OSError:
            raise RecordsError("git command failed") from None
        require(
            result.returncode in allowed,
            f"git command failed: {args[0]} ({result.returncode})",
        )
        return result

    def exclude(self):
        path = (
            self.git("rev-parse", "--git-path", "info/exclude")
            .stdout.decode()
            .rstrip("\n")
        )
        return absolute(self.repo / path)


def editor_command():
    try:
        words = shlex.split(os.getenv("VISUAL", os.getenv("EDITOR", "")))
    except ValueError:
        raise RecordsError("invalid records data") from None
    require(words and words[0], "VISUAL or EDITOR must name an editor")
    return words


def edit(editor, target):
    try:
        subprocess.run([*editor, target], check=True)
    except subprocess.CalledProcessError as error:
        raise RecordsError(f"Command failed ({error.returncode}): editor") from None
    except OSError:
        raise RecordsError("Could not run editor") from None


def workspace(vault, path, *, unpack=False):
    path = absolute(path)
    bits = mode(path)
    if unpack and not bits:
        require(
            stat.S_ISDIR(mode(path.parent)),
            f"workspace parent does not exist: {path.parent}",
        )
        root = path.parent.resolve(strict=True) / path.name
    else:
        if unpack:
            require(
                stat.S_ISDIR(bits) and not any(path.iterdir()),
                f"workspace must be an empty directory: {path}",
            )
        require(not stat.S_ISLNK(bits), f"workspace must not be a symlink: {path}")
        require(stat.S_ISDIR(bits), f"workspace is not a directory: {path}")
        root = path.resolve(strict=True)
    require(
        not root.is_relative_to(vault.repo),
        "plaintext workspaces must be outside the repository",
    )
    require(
        not bits & 0o077, "workspace permissions must not grant group or other access"
    )
    return root


def write_workspace(root, items):
    write_private(root / "format.json", encode(WORKSPACE_FORMAT, pretty=True) + "\n")
    collection = root / COLLECTION
    collection.mkdir(0o700)
    for i, item in enumerate(items):
        directory = collection / f"{i:03}"
        directory.mkdir(0o700)
        write_private(
            directory / "metadata.json", encode(metadata(item), pretty=True) + "\n"
        )
        write_private(directory / "body", item["body"])


def unpack_workspace(vault, path):
    root = workspace(vault, path, unpack=True)
    created = not mode(root)
    items = vault.decrypt()
    if created:
        root.mkdir(0o700)
    else:
        workspace(vault, root, unpack=True)
    complete = False
    try:
        write_workspace(root, items)
        print(f"unpacked {len(items)} records into {root}", flush=True)
        complete = True
    finally:
        if not complete:
            if created:
                shutil.rmtree(root)
            elif any(root.iterdir()):
                print(
                    f"records: protected workspace retained at {root}", file=sys.stderr
                )


def entries(directory, expected):
    require(
        set(os.listdir(directory)) == expected,
        f"unexpected files in protected workspace: {directory}",
    )


def read_workspace(vault, path):
    root = workspace(vault, path)
    entries(root, {"format.json", COLLECTION})
    header = read_object(root / "format.json", "workspace format")
    require(
        header.keys() <= WORKSPACE_FORMAT.keys(),
        "workspace format is not valid JSON (unknown field)",
    )
    require(
        header == WORKSPACE_FORMAT and not isinstance(header["version"], bool),
        "unsupported workspace format",
    )
    collection = root / COLLECTION
    require(
        stat.S_ISDIR(mode(collection)), f"missing collection directory: {COLLECTION}"
    )
    items = []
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


def pack_workspace(vault, path):
    items = read_workspace(vault, path)
    if equivalent(items, vault.decrypt()):
        print("records unchanged")
    else:
        vault.pack(items)


def edit_workspace(vault, collection, index):
    require(collection or not index, "an index requires a collection")
    require(collection in ("", COLLECTION), f"unknown collection: {collection}")
    if index:
        invalid = "record index must be a non-negative integer"
        require(re.fullmatch(r"[+-]?[0-9]+", index), invalid)
        digits = index.lstrip("+-0") or "0"
        require(
            len(digits) <= 19
            and int(digits) < 2**63
            and (not index.startswith("-") or digits == "0"),
            invalid,
        )
        index = digits.zfill(3)
    root = Path(tempfile.mkdtemp(prefix="dotfiles-records-"))
    complete = False
    try:
        root.chmod(0o700)
        root = workspace(vault, root)
        write_workspace(root, vault.decrypt())
        target = root / collection / index
        require(stat.S_ISDIR(mode(target)), "record does not exist")
        editor = editor_command()
        print(f"editing protected workspace {root}", flush=True)
        edit(editor, target)
        pack_workspace(vault, root)
        complete = True
    finally:
        if complete:
            shutil.rmtree(root)
        else:
            print(f"records: protected workspace retained at {root}", file=sys.stderr)


@dataclass
class Source:
    path: Path
    target: str
    record: dict
    index: int
    variant: int | None = None
    observed: str | None = None

    @property
    def entry(self):
        return (
            self.record
            if self.variant is None
            else self.record["variants"][self.variant]
        )

    @property
    def permissions(self):
        return 0o700 if self.record["executable"] else 0o600

    def matches(self, body):
        return stat.S_ISREG(mode(self.path)) and self.path.read_bytes() == body.encode()

    def verify(self, vault, body):
        directories(self.path.parent, "plaintext")
        if not self.matches(body):
            raise RecordsError(
                f"refusing to remove unverified plaintext record: {vault.relative(self.path)}"
            )


def sources(vault, items):
    for i, item in enumerate(items):
        for target in item["paths"]:
            yield Source(vault.source / target, target, item, i)
        for j, _ in enumerate(item.get("variants", ())):
            root = vault.source / ".variants" / COLLECTION / f"{i:03}" / f"{j:03}"
            for target in item["paths"]:
                yield Source(root / target, target, item, i, j)


def source_plan(vault, items):
    files = list(sources(vault, items))
    seen = set()
    for source in files:
        if source.path in seen:
            raise RecordsError(
                f"{COLLECTION} record {source.index:03} has a duplicate source path"
            )
        seen.add(source.path)
    require(
        vault.marker != vault.ignore and seen.isdisjoint((vault.marker, vault.ignore)),
        "plaintext records must not overlap records metadata",
    )
    seen.update((vault.marker, vault.ignore))
    disjoint(seen, "plaintext")
    return files


def utf16(value):
    # Preserve the vault CLI's UTF-16 sort order and column widths
    return value.encode("utf-16-be")


def layout(vault):
    rows = []
    for source in sources(vault, vault.decrypt()):
        name = f"{COLLECTION}/{source.index:03}"
        item = source.entry
        if source.variant is None:
            systems = ",".join(item["systems"]) or "all"
            flags = ",".join(key for key in FLAGS if item[key]) or "-"
        else:
            name += f".{source.variant:03}"
            systems = item["system"]
            flags = "variant,host-specific" if "hostname" in item else "variant"
        rows.append((name, systems, flags, source.target, vault.relative(source.path)))
    widths = (
        [max(len(utf16(row[i])) for row in rows) // 2 + 2 for i in range(4)]
        if rows
        else []
    )
    for row in rows:
        padded = (
            cell + " " * (width - len(utf16(cell)) // 2)
            for cell, width in zip(row, widths)
        )
        print("".join(padded) + row[-1])


@dataclass
class IgnoreBlock:
    path: Path
    kind: str
    entries: list[str]

    def __post_init__(self):
        self.begin = f"# BEGIN dotfiles {self.kind} records"
        self.end = f"# END dotfiles {self.kind} records"
        self.bits = mode(self.path)
        self.content = read_text(self.path, "ignore file") if self.bits else ""
        self.retained = re.sub(
            f"^{self.begin}\n.*?^{self.end}\n?",
            "",
            self.content,
            count=1,
            flags=re.MULTILINE | re.DOTALL,
        ).rstrip()
        lines = [self.retained, self.begin, *sorted(self.entries, key=utf16), self.end]
        self.updated = "\n".join(filter(None, lines))
        if self.kind == "decrypted":
            self.updated += "\n"

    def check(self, label):
        require(
            self.updated == self.content, f"{label} is stale, run `just records unpack`"
        )

    def clear(self):
        if not self.retained and self.kind == "decrypted":
            self.path.unlink()
        else:
            replace(self.path, self.retained + "\n" if self.retained else "", self.bits)


def search_overlay(vault, files, *, unpack=False):
    path = vault.ignore
    label = vault.relative(path)
    directories(path.parent, "plaintext")
    if unpack:
        tracked = vault.git("ls-files", "--error-unmatch", "--", label, allowed=(0, 1))
        require(
            tracked.returncode,
            f"refusing to modify tracked ripgrep ignore file: {label}",
        )
        require(
            not mode(path) or stat.S_ISREG(mode(path)),
            f"ripgrep ignore overlay must be a regular file: {label}",
        )
    else:
        require(stat.S_ISREG(mode(path)), "missing local ripgrep ignore overlay")
    paths = [
        "!/" + re.sub(r"[\\*?\[\]]", r"\\\g<0>", vault.relative(source.path))
        for source in files
    ]
    block = IgnoreBlock(path, "decrypted", paths)
    if not unpack:
        block.check("local ripgrep ignore overlay")
    return block


def git_excludes(vault, files, *, unpack=False):
    path = vault.exclude()
    if unpack:
        require(
            stat.S_ISDIR(mode(path.parent)),
            f"git exclude directory does not exist: {path.parent}",
        )
    else:
        require(
            stat.S_ISREG(mode(path)),
            "missing local Git exclude file, run `just records unpack`",
        )
    paths = [vault.relative(source.path) for source in files]
    paths.extend((vault.relative(vault.ignore), vault.relative(vault.marker)))
    require(
        all("\n" not in p and "\r" not in p for p in paths), "invalid Git exclude path"
    )
    block = IgnoreBlock(path, "encrypted", ["/" + p for p in paths])
    if unpack:
        replace(path, block.updated, block.bits or 0o600)
    else:
        block.check("local Git exclude block")
    # Check every path in one invocation without quoting or splitting filenames
    request = b"".join(p.encode() + b"\0" for p in paths)
    ignored = vault.git(
        "check-ignore", "--no-index", "--stdin", "-z", data=request, allowed=(0, 1)
    )
    require(
        ignored.stdout == request,
        "plaintext records are not excluded from Git, run `just records unpack`",
    )


def require_marker(vault):
    directories(vault.marker.parent, "plaintext")
    require(
        stat.S_ISREG(mode(vault.marker)),
        "records are not unpacked, run `just records unpack` first",
    )
    content = read_text(vault.marker, "records marker")
    require(
        parse_json(content, "records marker") == MARKER, "unsupported records marker"
    )


def unpack_source(vault):
    files = source_plan(vault, vault.decrypt())
    conflicts = []
    for source in files:
        directories(source.path.parent, "plaintext")
        if mode(source.path) and not source.matches(source.entry["body"]):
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
                write_private(path, source.entry["body"], source.permissions)
                rollback.callback(path.unlink, missing_ok=True)
            else:
                require(
                    source.matches(source.entry["body"]),
                    "refusing to overwrite changed plaintext records",
                )
                path.chmod(source.permissions)
        replace(vault.ignore, overlay.updated)
        publish = replace if marker else write_private
        publish(vault.marker, encode(MARKER) + "\n")
        rollback.pop_all()
    print(f"unpacked {len(files)} plaintext files into {vault.source}", flush=True)
    return files


def merge_edits(vault, files):
    # Each base or variant owns all its copies. Only agreeing edits can merge
    edits = {}
    for source in files:
        directories(source.path.parent, "plaintext")
        label = vault.relative(source.path)
        body = read_text(
            source.path,
            f"plaintext record {label}",
            f"missing plaintext record: {label}",
        )
        source.observed = source.entry["body"]
        if body != source.observed:
            key = source.index, source.variant
            source.observed = edits.setdefault(key, body)
            if source.observed != body:
                raise RecordsError(
                    f"plaintext copies for {COLLECTION} record {source.index:03} contain conflicting edits"
                )
    for source in files:
        key = source.index, source.variant
        if key in edits:
            source.entry["body"] = edits[key]
    return bool(edits)


def pack_source(vault):
    require_marker(vault)
    items = vault.decrypt()
    files = source_plan(vault, items)
    search_overlay(vault, files)
    if merge_edits(vault, files):
        vault.pack(items, sources=files)
    else:
        print("records unchanged")
    for source in files:
        source.verify(vault, source.entry["body"])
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
    exclude = vault.exclude()
    if stat.S_ISREG(mode(exclude)):
        IgnoreBlock(exclude, "encrypted", []).clear()
    print(f"concealed {len(files)} plaintext files in the encrypted vault")


def edit_source(vault, target):
    files = unpack_source(vault)
    editor = editor_command()
    path = vault.source
    if target:
        candidate = absolute(target)
        if candidate.is_relative_to(vault.repo) and any(
            s.path == candidate for s in files
        ):
            path = candidate
        else:
            normalized = target.removeprefix("~/")
            home = Path.home()
            if os.path.isabs(target) and candidate.is_relative_to(home):
                normalized = str(candidate.relative_to(home))
            require(
                any(s.target == normalized for s in files),
                f"unknown record path: {target}",
            )
            path = vault.source / normalized
    edit(editor, path)
    pack_source(vault)


def check(vault, path):
    if path:
        items = read_workspace(vault, path)
    else:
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
    print(f"validated {len(items)} records")


def runtime_file(root, path):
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


def previous_sources(manifest):
    invalid = "invalid previous runtime records manifest"
    try:
        previous = read_object(manifest, "previous runtime records manifest")
    except RecordsError:
        raise RecordsError(invalid) from None
    version = previous.get("version")
    files = previous.get("files")
    require(
        previous.keys() <= {"version", "files"}
        and (files is None or isinstance(files, list)),
        invalid,
    )
    if "version" in previous:
        require(
            type(version) is int or isinstance(version, float) and version.is_integer(),
            invalid,
        )
    require(version == DEPLOY_VERSION, "unsupported previous runtime records manifest")
    seen = set()
    for entry in files or ():
        require(
            isinstance(entry, dict)
            and entry.keys() <= {"type", "source", "target"}
            and all(isinstance(v, str) for v in entry.values()),
            invalid,
        )
        source = entry.get("source", "")
        path = Path(source)
        require(
            entry.get("type") == "symlink"
            and "\0" not in source
            and source == str(absolute(source))
            and path != manifest
            and path not in seen,
            "invalid previous runtime records source",
        )
        seen.add(path)
    return seen


def runtime_body(item, home, host):
    body = item["body"]
    for variant in item.get("variants", ()):
        if variant["system"] != sys.platform:
            continue
        if variant.get("hostname") == host:
            body = variant["body"]
            break
        if "hostname" not in variant:
            body = variant["body"]
    if item["render"]:
        values = {"@HOME@": str(home), "@HOSTNAME@": host}
        return re.sub("@HOME@|@HOSTNAME@", lambda m: values[m[0]], body)
    return body


def deploy(vault, directory):
    home, host = Path.home(), socket.gethostname()
    state = Path(os.getenv("XDG_STATE_HOME", home / ".local/state"))
    root = absolute(directory or state / "hjem/records")
    require(
        not root.is_relative_to("/nix/store") and not root.is_relative_to(vault.repo),
        "runtime records must stay outside the repository and Nix store",
    )
    manifest = root / ".manifest.json"
    files = {}
    links = []
    for item in vault.decrypt():
        if item["systems"] and sys.platform not in item["systems"]:
            continue
        body = runtime_body(item, home, host)
        for target in item["paths"]:
            path = root / target
            require(
                path != manifest and path not in files,
                "runtime record destinations must not overlap",
            )
            files[path] = body, 0o700 if item["executable"] else 0o600
            links.append(
                {"type": "symlink", "source": str(path), "target": str(home / target)}
            )
    disjoint({manifest, *files}, "runtime")
    encoded = encode({"version": DEPLOY_VERSION, "files": links}) + "\n"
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


def main(argv):
    parser = argparse.ArgumentParser(
        prog="records", description=__doc__, allow_abbrev=False
    )
    commands = parser.add_subparsers(dest="command", metavar="COMMAND", required=True)
    runtime = commands.add_parser(
        "deploy",
        help="Decrypt records into protected runtime files for Hjem",
        allow_abbrev=False,
    )
    runtime.add_argument("--directory", metavar="PATH")
    for name, description in (
        ("unpack", "Materialize records or decrypt a protected workspace"),
        ("pack", "Re-encrypt materialized records or a protected workspace"),
        ("check", "Validate the vault, records, or a protected workspace"),
        ("edit", "Materialize and edit the source tree or one record"),
    ):
        commands.add_parser(name, help=description).add_argument(
            "path", nargs="?", metavar="PATH"
        )
    commands.add_parser("layout", help="Show target-to-source mappings and attributes")
    protected = commands.add_parser("workspace-edit")
    protected.add_argument("collection", nargs="?", default="", metavar="COLLECTION")
    protected.add_argument("index", nargs="?", default="", metavar="INDEX")
    if not argv or argv[0] == "help":
        argv = [*argv[1:], "--help"]
    args = parser.parse_args(argv)
    vault = Vault()
    match args.command:
        case "deploy":
            deploy(vault, args.directory)
        case "unpack":
            if args.path is None:
                unpack_source(vault)
            else:
                unpack_workspace(vault, args.path)
        case "pack":
            if args.path is None:
                pack_source(vault)
            else:
                pack_workspace(vault, args.path)
        case "check":
            check(vault, args.path)
        case "edit":
            edit_source(vault, args.path)
        case "layout":
            layout(vault)
        case "workspace-edit":
            edit_workspace(vault, args.collection, args.index)


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, signal.default_int_handler)
    signal.signal(signal.SIGHUP, signal.default_int_handler)
    try:
        main(sys.argv[1:])
    except RecordsError as error:
        sys.exit(f"records: error: {error}")
    except OSError as error:
        sys.exit(f"records: error: {error.strerror or 'file operation failed'}")
    except (ValueError, RecursionError):
        sys.exit("records: error: invalid records data")
    except KeyboardInterrupt:
        sys.exit(130)
