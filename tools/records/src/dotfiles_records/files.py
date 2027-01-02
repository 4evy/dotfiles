"""Private file operations shared by the vault, workspaces and deployment."""

import os
import shlex
import stat
import subprocess
import tempfile
from collections.abc import Set
from pathlib import Path

from . import RecordsError, require


def absolute(path: str | os.PathLike[str]) -> Path:
    # Normalize dot segments, not symlinks: lstat must still see those
    return Path("/" + os.path.abspath(path).lstrip("/"))


def mode(path: Path) -> int:
    try:
        return path.lstat().st_mode
    except FileNotFoundError:
        return 0


def directories(
    path: Path, kind: str, *, create: bool = False, protect_from: Path | None = None
) -> None:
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


def disjoint(paths: Set[Path], kind: str) -> None:
    for path in paths:
        if any(parent in paths for parent in path.parents):
            raise RecordsError(f"{kind} record destinations must not overlap")


def read_text(path: Path, label: str, missing: str | None = None) -> str:
    require(stat.S_ISREG(mode(path)), missing or f"missing {label}")
    try:
        # Preserve CR, CRLF and BOMs exactly, including in edited bodies
        return path.read_text(encoding="utf-8", newline="")
    except UnicodeDecodeError:
        raise RecordsError(f"{label} is not valid UTF-8") from None


def write_private(
    path: Path, content: str | bytes, permissions: int = 0o600, *, durable: bool = False
) -> None:
    try:
        fd = os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
        try:
            with os.fdopen(fd, "wb") as stream:
                stream.write(content.encode() if isinstance(content, str) else content)
                stream.flush()
                os.fchmod(fd, permissions & 0o777)
                if durable:
                    os.fsync(fd)
        except BaseException:
            path.unlink(missing_ok=True)
            raise
    except OSError:
        raise RecordsError(f"could not write private file: {path}") from None


def replace(path: Path, content: str | bytes, permissions: int = 0o600) -> None:
    try:
        with tempfile.TemporaryDirectory(dir=path.parent, prefix=".dotfiles-write-") as stage:
            temporary = Path(stage) / "file"
            write_private(temporary, content, permissions, durable=True)
            temporary.replace(path)
    except OSError, RecordsError:
        raise RecordsError(f"could not replace file: {path}") from None


def edit(target: Path) -> None:
    words = shlex.split(os.getenv("VISUAL", os.getenv("EDITOR", "")))
    require(words and words[0], "VISUAL or EDITOR must name an editor")
    try:
        subprocess.run([*words, target], check=True)
    except subprocess.CalledProcessError as error:
        raise RecordsError(f"Command failed ({error.returncode}): editor") from None
    except OSError:
        raise RecordsError("Could not run editor") from None
