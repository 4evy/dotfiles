#!/usr/bin/env -S uv run --no-project --script
# /// script
# requires-python = "==3.15.*"
# dependencies = []
# ///

"""Publish native runtime outputs as a signed, flat GitHub release cache."""

import argparse
import hashlib
import json
import os
import re
import subprocess
from collections.abc import Collection, Iterable, Mapping, Sequence
from itertools import chain
from pathlib import Path
from tempfile import TemporaryDirectory
from typing import Literal, NotRequired, TypeGuard, TypedDict, cast

TAG = "nix-cache"
ROOT = "nix-cache-info"
SYSTEMS = ("aarch64-darwin", "x86_64-linux")
STORE_HASH = r"[0-9abcdfghijklmnpqrsvwxyz]{32}"
STORE_PATH = re.compile(rf"/nix/store/({STORE_HASH})-[A-Za-z0-9+._?=-]+")
ARCHIVE = re.compile(rf"({STORE_HASH})\.nar\.zst")
GENERATION = re.compile(r"paths-[0-9a-f]{64}\.json")


class PathInfo(TypedDict):
    signatures: NotRequired[list[str]]
    deriver: NotRequired[str | None]


class Release(TypedDict):
    id: int
    draft: bool
    prerelease: bool
    immutable: bool


class Asset(TypedDict):
    id: int
    name: str
    state: str
    size: int


class Cache(TypedDict):
    key: str


class Arguments(argparse.Namespace):
    command: Literal["build", "publish"]
    system: str
    key: Path


def is_string_list(value: object) -> TypeGuard[list[str]]:
    return isinstance(value, list) and all(isinstance(item, str) for item in value)


def string_list(value: object, source: str) -> list[str]:
    if not is_string_list(value):
        raise ValueError(f"Expected a JSON array of strings from {source}")
    return value


def output(*args: str) -> str:
    return subprocess.check_output(args, text=True).strip()


def names(path: str) -> tuple[str, str]:
    match = STORE_PATH.fullmatch(path)
    if not match:
        raise ValueError(f"Invalid store path: {path}")
    return f"{match[1]}.nar.zst", f"{match[1]}.narinfo"


def build(temp: Path, system: str, public_key: str) -> None:
    prefix = f".#lib.cachePackages.{system}"
    packages = string_list(
        json.loads(
            output("nix", "eval", "--json", prefix, "--apply", "builtins.attrNames")
        ),
        prefix,
    )
    roots = output(
        "nix",
        "build",
        "--no-link",
        "--print-out-paths",
        *(f"{prefix}.{name}" for name in packages),
    ).splitlines()
    closure = cast(
        "dict[str, PathInfo]",
        json.loads(
            output("nix", "path-info", "-r", "--json", "--json-format", "1", *roots)
        ),
    )
    signer = public_key.partition(":")[0] + ":"
    hits = {
        path
        for path, entry in closure.items()
        if any(sig.startswith(signer) for sig in entry.get("signatures", ()))
    }
    # Never republish upstream binaries or loose source files
    pending = {
        path
        for path, entry in closure.items()
        if entry.get("deriver") and not entry.get("signatures")
    }
    directory = temp / f"cache-{system}"
    directory.mkdir()
    if pending:
        # Nix needs references present during export, not in the artifact
        with TemporaryDirectory(dir=temp) as work:
            cache = Path(work)
            subprocess.run(
                [
                    "nix",
                    "copy",
                    "--to",
                    cache.as_uri() + "?compression=zstd&compression-level=3",
                    *pending,
                ],
                check=True,
            )
            for path in pending:
                archive, info = names(path)
                text = (cache / info).read_text(encoding="utf-8")
                url = re.search(r"^URL: (nar/[0-9a-z]+\.nar\.zst)$", text, re.MULTILINE)
                if not url:
                    raise ValueError(f"Unexpected NAR URL in {info}")
                (directory / archive).hardlink_to(cache / url[1])
                (directory / info).write_text(
                    text.replace(url[1], archive), encoding="utf-8"
                )
    (directory / "paths.json").write_text(
        json.dumps(sorted(hits | pending)), encoding="utf-8"
    )
    print(f"Reused {len(hits)} paths, staged {len(pending)}")


def assets() -> dict[str, Asset] | None:
    endpoint = f"repos/{{owner}}/{{repo}}/releases/tags/{TAG}"
    result = subprocess.run(
        ["gh", "api", endpoint], text=True, capture_output=True, check=False
    )
    if result.returncode:
        error: object = json.loads(result.stdout or "{}")
        if isinstance(error, dict) and error.get("status") == "404":
            return None
        result.check_returncode()
    release = cast("Release", json.loads(result.stdout))
    if release["draft"] or not release["prerelease"] or release["immutable"]:
        raise ValueError(f"Expected a mutable prerelease for {TAG}")
    pages = output(
        "gh",
        "api",
        "--paginate",
        "--slurp",
        f"repos/{{owner}}/{{repo}}/releases/{release['id']}/assets?per_page=100",
    )
    return {
        asset["name"]: asset
        for page in cast("list[list[Asset]]", json.loads(pages))
        for asset in page
    }


def uploaded(index: Mapping[str, Asset], name: str) -> bool:
    asset = index.get(name)
    return asset is not None and asset["state"] == "uploaded" and asset["size"] > 0


def remove(index: Mapping[str, Asset], name: str) -> None:
    if (asset := index.get(name)) is not None:
        endpoint = f"repos/{{owner}}/{{repo}}/releases/assets/{asset['id']}"
        subprocess.run(["gh", "api", "--method", "DELETE", endpoint], check=True)


def upload(cache: Path, files: Collection[str]) -> None:
    if files:
        subprocess.run(
            ["gh", "release", "upload", TAG, *(cache / f for f in files)], check=True
        )


def prune(index: Mapping[str, Asset], current: str, paths: Iterable[str]) -> None:
    # Keep two prior generations for machines that haven't pulled yet
    history = sorted(
        (name for name in index if GENERATION.fullmatch(name) and name != current),
        key=lambda name: index[name]["id"],
        reverse=True,
    )
    live = {name for path in paths for name in names(path)}
    for name in history[:2]:
        manifest = output("gh", "release", "download", TAG, "-p", name, "-O", "-")
        live.update(
            file
            for path in string_list(json.loads(manifest), name)
            for file in names(path)
        )
    for name in history[2:]:
        remove(index, name)
    for name in index:
        if (match := ARCHIVE.fullmatch(name)) and name not in live:
            remove(index, f"{match[1]}.narinfo")
            remove(index, name)


def sign(cache: Path, paths: Sequence[str], key: Path, public_key: str) -> None:
    store = cache.as_uri()
    subprocess.run(
        ["nix", "store", "sign", "--store", store, "--key-file", key, *paths],
        check=True,
    )
    subprocess.run(
        [
            "nix",
            "store",
            "verify",
            "--store",
            store,
            "--sigs-needed",
            "1",
            "--trusted-public-keys",
            public_key,
            *paths,
        ],
        check=True,
    )


def publish(temp: Path, cache: Path, key: Path, public_key: str) -> None:
    actual = subprocess.check_output(
        ["nix", "key", "convert-secret-to-public"], input=key.read_bytes()
    )
    if actual.decode().strip() != public_key:
        raise ValueError("NIX_CACHE_SIGNING_KEY does not match data/nix/caches.json")
    index = assets()
    sources: dict[str, Path] = {}
    for system in SYSTEMS:
        directory = temp / f"cache-{system}"
        manifest_path = directory / "paths.json"
        with manifest_path.open(encoding="utf-8") as file:
            paths = string_list(json.load(file), str(manifest_path))
        for path in paths:
            sources.setdefault(path, directory)
    manifest = json.dumps(sorted(sources)).encode()
    current = f"paths-{hashlib.sha256(manifest).hexdigest()}.json"
    (cache / current).write_bytes(manifest)
    (cache / ROOT).write_text("StoreDir: /nix/store\n", encoding="utf-8")
    pending: list[str] = []
    archives: list[str] = []
    metadata: list[str] = []
    for path, source in sources.items():
        archive, info = names(path)
        if index and uploaded(index, archive) and uploaded(index, info):
            continue
        for name in (archive, info):
            (cache / name).hardlink_to(source / name)
        pending.append(path)
        archives.append(archive)
        metadata.append(info)
    if pending:
        sign(cache, pending, key, public_key)
    if any((cache / name).stat().st_size >= 2**31 for name in archives):
        raise ValueError("NAR exceeds the GitHub release asset size limit")
    if len(set(index or {}) | {ROOT, current, *archives, *metadata}) > 1000:
        raise ValueError("Cache exceeds the GitHub release asset count limit")
    if index is None:
        subprocess.run(
            [
                "gh",
                "release",
                "create",
                TAG,
                "--prerelease",
                "--latest=false",
                "--target",
                os.environ["GITHUB_SHA"],
                "--title",
                "Nix binary cache",
                "--notes",
                "Signed native packages for 4evy/dotfiles.",
            ],
            check=True,
        )
        index = {}
    # Repair interrupted pairs before publishing. Never advertise a missing NAR
    for name in chain(metadata, archives):
        remove(index, name)
    upload(cache, archives)
    upload(cache, metadata)
    for name in (ROOT, current):
        if not uploaded(index, name):
            remove(index, name)
            upload(cache, [name])
    index = assets()
    required = {ROOT, current} | {name for path in sources for name in names(path)}
    if not index or not all(uploaded(index, name) for name in required):
        raise RuntimeError("Incomplete cache publication; skipping eviction")
    prune(index, current, sources)
    print(f"Published {len(pending)} of {len(sources)} paths")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("build").add_argument("system", choices=SYSTEMS)
    commands.add_parser("publish").add_argument("key", type=Path)
    args = parser.parse_args(namespace=Arguments())
    temp = Path(os.environ["RUNNER_TEMP"])
    with Path("data/nix/caches.json").open(encoding="utf-8") as file:
        caches = cast("list[Cache]", json.load(file))
    public_key = next(c["key"] for c in caches if c["key"].startswith("dotfiles-"))
    if args.command == "build":
        build(temp, args.system, public_key)
    else:
        with TemporaryDirectory(dir=temp) as work:
            publish(temp, Path(work), args.key, public_key)


if __name__ == "__main__":
    main()
