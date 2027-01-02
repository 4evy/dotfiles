#!/usr/bin/env nix
#! nix shell nixpkgs#python315 nixpkgs#gh nixpkgs#curl --command python3.15
# /// script
# requires-python = "==3.15.*"
# dependencies = []
# ///

"""Refresh repository-owned binary versions and all supported platform hashes"""

import argparse
import base64
import csv
import hashlib
import io
import json
import os
import re
import stat
import subprocess
import tempfile
import xml.etree.ElementTree as ET
from collections.abc import Callable
from fnmatch import fnmatchcase
from pathlib import Path
from typing import NamedTuple, cast


type JsonObject = dict[str, object]
type Snapshot = dict[str, dict[str, str]]


class ReleaseAsset(NamedTuple):
    name: str
    api_url: str
    digest: str


class Options(argparse.Namespace):
    package: str
    version: str | None


def json_object(value: object) -> JsonObject:
    if not isinstance(value, dict):
        raise TypeError("Expected a JSON object")
    # JSON object keys are always strings
    return cast(JsonObject, value)


def json_array(value: object) -> list[object]:
    if not isinstance(value, list):
        raise TypeError("Expected a JSON array")
    return cast("list[object]", value)


def string_field(value: JsonObject, key: str) -> str:
    field = value[key]
    if not isinstance(field, str):
        raise TypeError(f"Expected a string for {key}")
    return field


def release_asset(
    repository: str, tag: str, assets: list[ReleaseAsset], pattern: str
) -> tuple[ReleaseAsset, bytes]:
    matches = [asset for asset in assets if fnmatchcase(asset.name, pattern)]
    if len(matches) != 1:
        raise ValueError(f"Expected one release asset matching {pattern}")
    asset = matches[0]
    if re.fullmatch(r"sha256:[0-9a-f]{64}", asset.digest):
        return asset, bytes.fromhex(asset.digest.removeprefix("sha256:"))

    # Older releases lack digests; stream through gh rather than browser URLs
    command = [
        "gh",
        "release",
        "download",
        tag,
        "--repo",
        repository,
        "--pattern",
        asset.name,
        "--output",
        "-",
    ]
    with subprocess.Popen(command, stdout=subprocess.PIPE) as download:
        # Popen's default buffering gives the binary pipe a readinto method
        stream = cast("io.BufferedReader", download.stdout)
        digest = hashlib.file_digest(stream, "sha256").digest()
        if status := download.wait():
            raise subprocess.CalledProcessError(status, command)
    return asset, digest


def fetch(url: str) -> bytes:
    return subprocess.check_output(["curl", "-fsSL", url])


def prefetch(url: str) -> str:
    command = [
        "nix",
        "--extra-experimental-features",
        "nix-command",
        "store",
        "prefetch-file",
        "--json",
        "--",
        url,
    ]
    result = json_object(json.loads(subprocess.check_output(command)))
    return string_field(result, "hash")


def rex_sources() -> Snapshot:
    blob = "https://blob.superlogical.com"
    release = json_object(json.loads(fetch(f"{blob}/api/releases/rex/snapshot")))
    app = ET.fromstring(fetch(f"{blob}/public/rex-app/snapshot-arm64/appcast.xml"))
    if (item := app.find("channel/item")) is None or (
        enclosure := item.find("enclosure")
    ) is None:
        raise ValueError("Incomplete Rex appcast")
    ns = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
    version = string_field(release, "version")
    artifacts = [json_object(value) for value in json_array(release["artifacts"])]
    hashes: dict[str, str] = {}
    for system, filename in {
        "aarch64-darwin": "rex-darwin-arm64.zip",
        "aarch64-linux": "rex-linux-arm64.tar.gz",
        "x86_64-linux": "rex-linux-amd64.tar.gz",
    }.items():
        [artifact] = [a for a in artifacts if a["filename"] == filename]
        hashes[system] = prefetch(string_field(artifact, "downloadUrl"))

    return {
        "server": {
            "version": version,
            "rev": string_field(release, "commit"),
            "supportHash": prefetch(
                f"https://pkgs.superlogical.com/rex/nix/snapshot/{version}.tar.gz"
            ),
        },
        "app": {
            "version": item.findtext(ns + "shortVersionString", default=""),
            "build": item.findtext(ns + "version", default=""),
            "hash": prefetch(enclosure.attrib["url"]),
        },
        "hashes": hashes,
    }


def super_engineering_sources() -> Snapshot:
    base = "https://releases.super.engineering"
    manifest = json_object(json.loads(fetch(f"{base}/linux/nightly/manifest.json")))
    linux = json_object(json.loads(base64.b64decode(string_field(manifest, "payload"))))
    darwin = json_object(
        json_object(json.loads(fetch(f"{base}/latest-v2.json")))["nightly"]
    )
    linux_artifacts = json_object(linux["artifacts"])
    arm = json_object(linux_artifacts["aarch64-unknown-linux-gnu"])
    x86 = json_object(linux_artifacts["x86_64-unknown-linux-gnu"])
    mac = json_object(json_object(darwin["artifacts"])["aarch64-apple-darwin"])
    return {
        "linux": {
            "version": "0-unstable-" + string_field(linux, "date"),
            "rev": string_field(x86, "commit"),
        },
        "darwin": {
            "version": "0-unstable-" + string_field(darwin, "date"),
            "rev": string_field(mac, "sha"),
        },
        "hashes": {
            "aarch64-darwin": prefetch(string_field(mac, "url")),
            "aarch64-linux": prefetch(string_field(arm, "url")),
            "x86_64-linux": prefetch(string_field(x86, "url")),
        },
    }


def write_pin(path: Path, updated: str) -> None:
    if updated == path.read_text():
        return
    with tempfile.NamedTemporaryFile(
        "w", prefix=f".{path.name}.", dir=path.parent, delete_on_close=False
    ) as output:
        output.write(updated)
        os.fchmod(output.fileno(), stat.S_IMODE(path.stat().st_mode))
        output.close()
        Path(output.name).replace(path)


def resolve_release(
    repository: str,
    prefix: str,
    version: str | None,
    patterns: dict[str, str],
) -> tuple[str, dict[str, tuple[ReleaseAsset, bytes]]]:
    command = [
        "gh",
        "release",
        "view",
        "--repo",
        repository,
        "--json",
        "tagName,assets",
    ]
    if version is not None:
        command.extend(["--", f"{prefix}{version}"])
    release = json_object(json.loads(subprocess.check_output(command)))
    tag = string_field(release, "tagName")
    if not tag.startswith(prefix):
        raise ValueError(f"Unexpected release tag: {tag}")
    if version is None:
        version = tag.removeprefix(prefix)
    elif tag != f"{prefix}{version}":
        raise ValueError(f"Release tag does not match selected version: {tag}")
    if not re.fullmatch(r"[0-9]+(?:\.[0-9]+)+", version):
        raise ValueError(f"Unexpected binary release version: {version}")

    assets = [
        ReleaseAsset(
            string_field(asset, "name"),
            string_field(asset, "apiUrl"),
            "" if asset.get("digest") is None else string_field(asset, "digest"),
        )
        for asset in map(json_object, json_array(release["assets"]))
    ]
    return version, {
        platform: release_asset(
            repository, tag, assets, pattern.format(version=version)
        )
        for platform, pattern in patterns.items()
    }


def update_bun(requested: str | None) -> None:
    path = Path("data/nix/bun-assets.tsv")
    versions = Path(".tool-versions")
    version_text = versions.read_text()
    [current] = re.findall(r"^bun (\S+)$", version_text, re.MULTILINE)
    with path.open(newline="") as source:
        patterns = {
            platform: f"{archive}.zip"
            for platform, archive, _, _ in csv.reader(source, dialect="excel-tab")
        }
    version, resolved = resolve_release(
        "oven-sh/bun", "bun-v", current if requested == "skip" else requested, patterns
    )
    with io.StringIO(newline="") as rows:
        csv.writer(rows, dialect="excel-tab", lineterminator="\n").writerows(
            (platform, asset.name.removesuffix(".zip"), digest.hex(), asset.api_url)
            for platform, (asset, digest) in resolved.items()
        )
        write_pin(path, rows.getvalue())
    write_pin(
        versions,
        re.sub(r"^bun \S+$", f"bun {version}", version_text, flags=re.MULTILINE),
    )


def main() -> None:
    snapshots: dict[str, Callable[[], Snapshot]] = {
        "rex": rex_sources,
        "super-engineering": super_engineering_sources,
    }
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "package", choices=["bun", "helium-darwin", "mitos", *snapshots]
    )
    parser.add_argument("--version")
    args = parser.parse_args(namespace=Options())

    if args.package in snapshots:
        # Same-day builds can change; publish only a complete set of fresh pins
        snapshot = snapshots[args.package]()
        if not all(value for group in snapshot.values() for value in group.values()):
            raise ValueError(f"Incomplete {args.package} release")
        path = Path("packages") / args.package / "sources.json"
        write_pin(path, json.dumps(snapshot, indent=2) + "\n")
        return

    if not os.getenv("GH_TOKEN") and (token := os.getenv("RENOVATE_TOKEN")):
        os.environ["GH_TOKEN"] = token
    if args.package == "bun":
        update_bun(args.version)
        return

    path = Path("data/nix") / f"{args.package}.json"
    pin = json_object(json.loads(path.read_text()))
    if args.package == "mitos":
        repository, prefix = "mitos-editor/mitos", "v"
        patterns = {
            "aarch64-darwin": "mitos-v{version}-aarch64-macos.tar.xz",
            "x86_64-linux": "mitos_{version}-*_amd64.deb",
        }
    else:
        repository, prefix = "imputnet/helium-macos", ""
        patterns = {"aarch64-darwin": string_field(pin, "asset")}
    requested = string_field(pin, "version") if args.version == "skip" else args.version
    version, resolved = resolve_release(repository, prefix, requested, patterns)
    pin["version"] = version
    if args.package == "mitos":
        platforms = json_object(pin["assets"])
        for platform, (metadata, digest) in resolved.items():
            asset = json_object(platforms[platform])
            asset["asset"] = metadata.name
            asset["hash"] = "sha256-" + base64.b64encode(digest).decode()
    else:
        _, digest = resolved["aarch64-darwin"]
        pin["hash"] = "sha256-" + base64.b64encode(digest).decode()
    write_pin(path, json.dumps(pin, indent=2) + "\n")


if __name__ == "__main__":
    main()
