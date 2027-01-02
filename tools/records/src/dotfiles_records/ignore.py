"""Maintain local Git exclusions and ripgrep's plaintext search overlay."""

import re
import stat
from collections.abc import Collection, Iterable
from dataclasses import dataclass
from pathlib import Path
from subprocess import CompletedProcess
from typing import TYPE_CHECKING, Literal

from . import require
from .files import absolute, directories, mode, read_text, replace
from .vault import Vault, run

if TYPE_CHECKING:
    from .source import Source


def git(
    vault: Vault, *args: str, data: bytes | None = None, allowed: Collection[int] = (0,)
) -> CompletedProcess[bytes]:
    return run("git", ["git", "-C", vault.repo, *args], data=data, allowed=allowed)


def exclude(vault: Vault) -> Path:
    path = git(vault, "rev-parse", "--git-path", "info/exclude").stdout.decode().rstrip("\n")
    return absolute(vault.repo / path)


def utf16(value: str) -> bytes:
    # Preserve the vault CLI's UTF-16 sort order and column widths
    return value.encode("utf-16-be")


@dataclass
class IgnoreBlock:
    path: Path
    kind: Literal["decrypted", "encrypted"]
    entries: list[str]

    def __post_init__(self) -> None:
        begin = f"# BEGIN dotfiles {self.kind} records"
        end = f"# END dotfiles {self.kind} records"
        self.bits: int = mode(self.path)
        self.content: str = read_text(self.path, "ignore file") if self.bits else ""
        self.retained: str = re.sub(
            f"^{begin}\n.*?^{end}\n?",
            "",
            self.content,
            count=1,
            flags=re.MULTILINE | re.DOTALL,
        ).rstrip()
        lines = [self.retained, begin, *sorted(self.entries, key=utf16), end]
        self.updated: str = "\n".join(filter(None, lines))
        if self.kind == "decrypted":
            self.updated += "\n"

    def check(self, label: str) -> None:
        require(self.updated == self.content, f"{label} is stale, run `just records unpack`")

    def clear(self) -> None:
        if not self.retained and self.kind == "decrypted":
            self.path.unlink()
        else:
            replace(self.path, self.retained + "\n" if self.retained else "", self.bits)


def search_overlay(vault: Vault, files: Iterable[Source], *, unpack: bool = False) -> IgnoreBlock:
    path = vault.ignore
    label = vault.relative(path)
    directories(path.parent, "plaintext")
    if unpack:
        tracked = git(vault, "ls-files", "--error-unmatch", "--", label, allowed=(0, 1))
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
        "!/" + re.sub(r"[\\*?\[\]]", r"\\\g<0>", vault.relative(source.path)) for source in files
    ]
    block = IgnoreBlock(path, "decrypted", paths)
    if not unpack:
        block.check("local ripgrep ignore overlay")
    return block


def git_excludes(vault: Vault, files: Iterable[Source], *, unpack: bool = False) -> None:
    path = exclude(vault)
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
    require(all("\n" not in p and "\r" not in p for p in paths), "invalid Git exclude path")
    block = IgnoreBlock(path, "encrypted", ["/" + p for p in paths])
    if unpack:
        replace(path, block.updated, block.bits or 0o600)
    else:
        block.check("local Git exclude block")
    # Check every path in one invocation without quoting or splitting filenames
    request = ("\0".join(paths) + "\0").encode()
    ignored = git(
        vault,
        "check-ignore",
        "--no-index",
        "--stdin",
        "-z",
        data=request,
        allowed=(0, 1),
    )
    require(
        ignored.stdout == request,
        "plaintext records are not excluded from Git, run `just records unpack`",
    )
