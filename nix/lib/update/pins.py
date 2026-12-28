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
import json
import os
import re
import stat
import subprocess
import tempfile
import xml.etree.ElementTree as ET
from fnmatch import fnmatchcase
from pathlib import Path


def release_asset(repository, release, pattern):
    matches = [a for a in release["assets"] if fnmatchcase(a["name"], pattern)]
    if len(matches) != 1:
        raise ValueError(f"Expected one release asset matching {pattern}")
    asset = matches[0]
    digest = asset.get("digest") or ""
    if re.fullmatch(r"sha256:[0-9a-f]{64}", digest):
        return asset, bytes.fromhex(digest.removeprefix("sha256:"))

    # Older releases lack digests; stream through gh rather than browser URLs
    command = [
        "gh",
        "release",
        "download",
        release["tagName"],
        "--repo",
        repository,
        "--pattern",
        asset["name"],
        "--output",
        "-",
    ]
    with subprocess.Popen(command, stdout=subprocess.PIPE) as download:
        digest = hashlib.file_digest(download.stdout, "sha256").digest()
        if status := download.wait():
            raise subprocess.CalledProcessError(status, command)
    return asset, digest


def fetch(url):
    return subprocess.check_output(["curl", "-fsSL", url])


def prefetch(url):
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
    return json.loads(subprocess.check_output(command))["hash"]


def rex_sources():
    blob = "https://blob.superlogical.com"
    release = json.loads(fetch(f"{blob}/api/releases/rex/snapshot"))
    app = ET.fromstring(fetch(f"{blob}/public/rex-app/snapshot-arm64/appcast.xml"))
    item = app.find("channel/item")
    ns = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
    version = release["version"]
    hashes = {}
    for system, filename in {
        "aarch64-darwin": "rex-darwin-arm64.zip",
        "aarch64-linux": "rex-linux-arm64.tar.gz",
        "x86_64-linux": "rex-linux-amd64.tar.gz",
    }.items():
        [artifact] = [a for a in release["artifacts"] if a["filename"] == filename]
        hashes[system] = prefetch(artifact["downloadUrl"])

    return {
        "server": {
            "version": version,
            "rev": release["commit"],
            "supportHash": prefetch(
                f"https://pkgs.superlogical.com/rex/nix/snapshot/{version}.tar.gz"
            ),
        },
        "app": {
            "version": item.findtext(ns + "shortVersionString"),
            "build": item.findtext(ns + "version"),
            "hash": prefetch(item.find("enclosure").attrib["url"]),
        },
        "hashes": hashes,
    }


def super_engineering_sources():
    base = "https://releases.super.engineering"
    manifest = json.loads(fetch(f"{base}/linux/nightly/manifest.json"))
    linux = json.loads(base64.b64decode(manifest["payload"]))
    darwin = json.loads(fetch(f"{base}/latest-v2.json"))["nightly"]
    arm = linux["artifacts"]["aarch64-unknown-linux-gnu"]
    x86 = linux["artifacts"]["x86_64-unknown-linux-gnu"]
    mac = darwin["artifacts"]["aarch64-apple-darwin"]
    return {
        "linux": {"version": "0-unstable-" + linux["date"], "rev": x86["commit"]},
        "darwin": {"version": "0-unstable-" + darwin["date"], "rev": mac["sha"]},
        "hashes": {
            "aarch64-darwin": prefetch(mac["url"]),
            "aarch64-linux": prefetch(arm["url"]),
            "x86_64-linux": prefetch(x86["url"]),
        },
    }


def write_pin(path, updated):
    if updated == path.read_text():
        return
    with tempfile.NamedTemporaryFile(
        "w", prefix=f".{path.name}.", dir=path.parent, delete_on_close=False
    ) as output:
        output.write(updated)
        os.fchmod(output.fileno(), stat.S_IMODE(path.stat().st_mode))
        output.close()
        Path(output.name).replace(path)


def main():
    snapshots = {"rex": rex_sources, "super-engineering": super_engineering_sources}
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "package", choices=["bun", "helium-darwin", "mitos", *snapshots]
    )
    parser.add_argument("--version")
    args = parser.parse_args()

    if args.package in snapshots:
        # Same-day builds can change; publish only a complete set of fresh pins
        pin = snapshots[args.package]()
        for group in pin.values():
            if not all(isinstance(value, str) and value for value in group.values()):
                raise ValueError(f"Incomplete {args.package} release")
        path = Path("packages") / args.package / "sources.json"
        write_pin(path, json.dumps(pin, indent=2) + "\n")
        return

    if not os.getenv("GH_TOKEN") and os.getenv("RENOVATE_TOKEN"):
        os.environ["GH_TOKEN"] = os.environ["RENOVATE_TOKEN"]
    if args.package == "bun":
        path = Path("data/nix/bun-assets.tsv")
        repository, prefix = "oven-sh/bun", "bun-v"
        versions = Path(".tool-versions")
        version_text = versions.read_text()
        [current] = re.findall(r"^bun (\S+)$", version_text, re.MULTILINE)
        with path.open(newline="") as source:
            assets = {
                platform: f"{archive}.zip"
                for platform, archive, _, _ in csv.reader(source, dialect="excel-tab")
            }
    elif args.package == "mitos":
        path = Path("data/nix/mitos.json")
        repository, prefix = "mitos-editor/mitos", ""
        pin = json.loads(path.read_text())
        current = pin["version"]
        assets = {
            "aarch64-darwin": "mitos-{version}-aarch64-macos.tar.xz",
            "x86_64-linux": "mitos_*{version}_amd64.deb",
        }
    else:
        path = Path("data/nix/helium-darwin.json")
        repository, prefix = "imputnet/helium-macos", ""
        pin = json.loads(path.read_text())
        current = pin["version"]
        assets = {"aarch64-darwin": pin["asset"]}
    version = current if args.version == "skip" else args.version
    if version is None and args.package == "mitos":
        # GitHub's latest endpoint excludes nightly prereleases
        version = subprocess.check_output(
            [
                "gh",
                "release",
                "list",
                "--repo",
                repository,
                "--exclude-drafts",
                "--json",
                "tagName",
                "--jq",
                'first(.[].tagName | select(startswith("nightly-")))',
            ],
            text=True,
        ).strip()
        if not version:
            raise ValueError("No Mitos nightly release found")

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
    release = json.loads(subprocess.check_output(command))
    tag = release["tagName"]
    if not tag.startswith(prefix):
        raise ValueError(f"Unexpected release tag: {tag}")
    if version is None:
        version = tag.removeprefix(prefix)
    elif tag != f"{prefix}{version}":
        raise ValueError(f"Release tag does not match selected version: {tag}")
    pattern = (
        r"nightly-\d{4}-\d{2}-\d{2}-[a-f0-9]{12}"
        if args.package == "mitos"
        else r"[0-9]+(?:\.[0-9]+)+"
    )
    if not re.fullmatch(pattern, version):
        raise ValueError(f"Unexpected binary release version: {version}")

    resolved = {
        platform: release_asset(repository, release, pattern.format(version=version))
        for platform, pattern in assets.items()
    }
    if args.package == "bun":
        rows = "".join(
            f"{platform}\t{asset['name'].removesuffix('.zip')}\t"
            f"{digest.hex()}\t{asset['apiUrl']}\n"
            for platform, (asset, digest) in resolved.items()
        )
        write_pin(path, rows)
        write_pin(
            versions,
            re.sub(r"^bun \S+$", f"bun {version}", version_text, flags=re.MULTILINE),
        )
    else:
        pin["version"] = version
        for platform, (metadata, digest) in resolved.items():
            asset = pin["assets"][platform] if args.package == "mitos" else pin
            if args.package == "mitos":
                asset["asset"] = metadata["name"]
            asset["hash"] = "sha256-" + base64.b64encode(digest).decode()
        write_pin(path, json.dumps(pin, indent=2) + "\n")


if __name__ == "__main__":
    main()
