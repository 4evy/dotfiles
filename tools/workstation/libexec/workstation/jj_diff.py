#!/usr/bin/env nix
#! nix shell nixpkgs#python315 --command python3.15
# /// script
# requires-python = "==3.15.*"
# dependencies = []
# ///

import filecmp
import json
import os
import re
import shutil
import signal
import subprocess
import sys
from collections.abc import Callable, Iterator
from contextlib import ExitStack, contextmanager
from pathlib import Path
from types import FrameType
from typing import Never


# jj gives us relative, disposable snapshot directories, never a checkout
def safe(path: str) -> bool:
    return not {"", ".", ".."}.intersection(path.split("/"))


@contextmanager
def unpack(vault: Path, repository: Path) -> Iterator[None]:
    encrypted = vault.with_name(".records.yaml.encrypted")
    if encrypted.exists(follow_symlinks=False):
        raise ValueError(f"Temporary encrypted vault already exists: {encrypted}")
    vault.rename(encrypted)
    try:
        subprocess.run(
            [
                "just",
                "--justfile",
                repository / "Justfile",
                "records",
                "unpack",
                vault.absolute(),
            ],
            env={
                **os.environ,
                "RECORDS_FILE": str(encrypted.absolute()),
                "RECORDS_REPOSITORY": str(repository),
            },
            stdout=subprocess.DEVNULL,
            check=True,
        )
        encrypted.unlink()
        for metadata in vault.glob("*/*/metadata.json"):
            body = metadata.with_name("body")
            if not metadata.is_file(follow_symlinks=False) or not body.is_file(
                follow_symlinks=False
            ):
                continue
            record: object = json.loads(metadata.read_bytes())
            paths: object = record.get("paths") if isinstance(record, dict) else None
            if (
                not isinstance(paths, list)
                or not paths
                or not isinstance(first := paths[0], str)
                or not safe(first)
            ):
                raise ValueError(f"Invalid record target in {metadata}")
            target = metadata.parent / "target" / first
            target.parent.mkdir(parents=True, exist_ok=True)
            body.rename(target)
        yield
    finally:
        if vault.exists():
            shutil.rmtree(vault)


def patch(left: str, right: str, color: bool) -> bytes:
    result = subprocess.run(
        [
            "git",
            "--no-pager",
            "-c",
            "color.diff.meta=normal",
            "diff",
            "--no-index",
            "--no-ext-diff",
            "--no-textconv",
            "--no-renames",
            "--color=always" if color else "--color=never",
            "--src-prefix=a/",
            "--dst-prefix=b/",
            "--",
            left,
            right,
        ],
        stdout=subprocess.PIPE,
        check=False,
    )
    if result.returncode not in (0, 1):
        result.check_returncode()
    # Strip snapshot names only in headers, never in the file contents
    names = re.compile(
        rb"([ab]/)(?:"
        + re.escape(os.fsencode(left))
        + b"|"
        + re.escape(os.fsencode(right))
        + rb")/"
    )
    return re.sub(
        rb"^(?:diff --git |--- |\+\+\+ |Binary files ).*",
        lambda m: names.sub(rb"\1", m[0]),
        result.stdout,
        flags=re.MULTILINE,
    )


def diffstat(data: bytes, width: str, color: bool) -> bytes:
    status = b"M"

    def annotate(match: re.Match[bytes]) -> bytes:
        nonlocal status
        line = match[0]
        if line.startswith(b"diff --git "):
            status = b"M"
        elif line.startswith(b"new file mode "):
            status = b"A"
        elif line.startswith(b"deleted file mode "):
            status = b"D"
        else:
            return re.sub(
                rb"^(--- a/|\+\+\+ b/|Binary files a/)| (and b/)",
                lambda m: m[0] + status + b" ",
                line,
            )
        return line

    annotated = re.sub(
        rb"^(?:diff --git |new file mode |deleted file mode |--- a/|\+\+\+ b/|Binary files a/).*",
        annotate,
        data,
        flags=re.MULTILINE,
    )
    result = subprocess.check_output(
        [
            "diffstat",
            "-E",
            "-p",
            "1",
            "-r",
            "2",
            "-w",
            width,
            *(["-C"] if color else []),
        ],
        input=annotated,
    )
    styles = {b"A": b"\x1b[32m", b"D": b"\x1b[31m", b"M": b"\x1b[36m"}

    def highlight(match: re.Match[bytes]) -> bytes:
        name = match[1]
        if not color:
            return name
        return styles[name[:1]] + name + b"\x1b[0m"

    return re.sub(rb"^ ([AMD] .*?)(?= \|)", highlight, result, flags=re.MULTILINE)


def interrupted(signum: int, _frame: FrameType | None) -> Never:
    raise SystemExit(128 + signum)


def render(args: list[str], usage_error: Callable[[str], Never]) -> None:
    if len(args) != 5 or args[0] not in ("patch", "stat"):
        usage_error("Expected patch|stat LEFT RIGHT DOTFILES_REPOSITORY WIDTH")
    mode, left, right, repo, width = args
    if not all(
        safe(path)
        and Path(path).is_dir()
        and Path(path).resolve() == Path(path).absolute()
        for path in (left, right)
    ):
        usage_error("Snapshot paths must be safe relative directories")
    repository = Path(repo).absolute()
    if not repo or not (repository / "Justfile").is_file(follow_symlinks=False):
        usage_error("Dotfiles repository must contain a Justfile")
    if not re.fullmatch(r"[0-9]+", width) or not 1 <= int(width) < 2**53:
        usage_error(f"Invalid output width: {width}")

    for sig in (signal.SIGHUP, signal.SIGTERM):
        signal.signal(sig, interrupted)
    color = "NO_COLOR" not in os.environ
    # Leave symlinks to Git without probing their targets for a vault
    vaults = [
        vault
        for vault in (Path(path) / "secrets/records.yaml" for path in (left, right))
        if not vault.parent.is_symlink() and vault.is_file(follow_symlinks=False)
    ]
    with ExitStack() as stack:
        if len(vaults) != 2 or not filecmp.cmp(vaults[0], vaults[1], shallow=False):
            for vault in vaults:
                stack.enter_context(unpack(vault, repository))
        data = patch(left, right, color and mode == "patch")
    # diffstat consumes a plain patch, optionally adding its own colors
    sys.stdout.buffer.write(data if mode == "patch" else diffstat(data, width, color))
