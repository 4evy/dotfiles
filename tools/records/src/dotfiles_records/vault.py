"""Repository discovery and verified SOPS transactions."""

import os
import stat
import subprocess
import sys
import tempfile
from collections.abc import Callable, Collection, Mapping, Sequence
from pathlib import Path

from . import RecordsError, require
from .codec import encode, parse_json
from .files import absolute, mode, write_private
from .model import COLLECTION, Record, validate

VAULT = "secrets/records.yaml"
ITEMS = '["items"]'


def run(
    name: str,
    command: Sequence[str | Path],
    *,
    data: bytes | None = None,
    env: Mapping[str, str] | None = None,
    allowed: Collection[int] = (0,),
) -> subprocess.CompletedProcess[bytes]:
    # Keep the controlling terminal for key helpers, never echo private errors
    try:
        result = subprocess.run(
            command,
            check=False,
            env=env,
            input=data,
            stdin=subprocess.DEVNULL if data is None else None,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
        )
    except OSError:
        raise RecordsError(f"{name} command failed") from None
    require(result.returncode in allowed, f"{name} command failed")
    return result


def default_repository() -> Path:
    for start in (Path.cwd(), Path(sys.executable).parent, Path(__file__).resolve().parent):
        for root in (start, *start.parents):
            if all((root / p).is_file(follow_symlinks=False) for p in (VAULT, ".sops.yaml")):
                return root
    return Path.cwd()


class Vault:
    def __init__(self) -> None:
        configured = os.getenv("RECORDS_REPOSITORY")
        try:
            root = default_repository() if configured is None else Path(configured)
            self.repo = root.resolve(strict=True)
        except OSError, RuntimeError:
            raise RecordsError("resolve records repository failed") from None
        self.file = absolute(os.getenv("RECORDS_FILE", self.repo / VAULT))
        self.marker = absolute(os.getenv("RECORDS_MARKER", self.repo / ".records-unpacked"))
        self.source = absolute(os.getenv("RECORDS_SOURCE", self.repo / "home/records"))
        self.ignore = absolute(os.getenv("RECORDS_SEARCH_IGNORE", self.repo / ".ignore"))

    def relative(self, path: Path) -> str:
        return os.path.relpath(path, self.repo)

    def sops(self, *args: str | Path, data: bytes | None = None) -> str:
        env = os.environ.copy()
        config = self.repo / ".sops.yaml"
        helper = self.repo / "home/files/.local/lib/sops/sops.sh"
        if not env.get("SOPS_CONFIG") and config.is_file(follow_symlinks=False):
            env["SOPS_CONFIG"] = str(config)
        if sys.platform == "darwin" and not env.get("SOPS_AGE_KEY_CMD"):
            if helper.is_file(follow_symlinks=False) and os.access(helper, os.X_OK):
                env["SOPS_AGE_KEY_CMD"] = str(helper)
        command = [env.get("RECORDS_SOPS", "sops"), *args]
        return run("sops", command, data=data, env=env).stdout.decode()

    def decrypt(self, path: Path | None = None) -> list[Record]:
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
        if not isinstance(manifest, dict) or manifest.keys() != {COLLECTION}:
            raise RecordsError(f"manifest must contain exactly {COLLECTION}")
        payload = manifest[COLLECTION]
        if not isinstance(payload, str):
            raise RecordsError(f"encrypted {COLLECTION} manifest must be a string")
        return validate(parse_json(payload, "encrypted manifest"))

    def pack(
        self, items: list[Record], *, before_publish: Callable[[], None] | None = None
    ) -> None:
        encoded = encode({COLLECTION: encode(items)}).encode()
        bits = mode(self.file)
        require(stat.S_ISREG(bits), "encrypted vault must be a regular file")
        with tempfile.TemporaryDirectory(
            dir=self.file.parent, prefix=self.file.name + ".sops."
        ) as stage:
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
            require(self.decrypt(scratch) == items, "encrypted vault did not round-trip")
            if before_publish:
                before_publish()
            with scratch.open("r+b") as stream:
                os.fchmod(stream.fileno(), bits & 0o777)
                os.fsync(stream.fileno())
            scratch.replace(self.file)
        print(f"packed {len(items)} records into the encrypted vault")
