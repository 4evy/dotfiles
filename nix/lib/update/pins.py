#!/usr/bin/env nix
#! nix shell nixpkgs#python315 nixpkgs#gh --command python3.15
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
from pathlib import Path

GITHUB_SHA256_DIGEST = re.compile(r"sha256:[0-9a-f]{64}")


class BunAssetTSV(csv.excel_tab):
    lineterminator = "\n"
    quotechar = None
    quoting = csv.QUOTE_NONE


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
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("package", choices=["bun", "helium-darwin", "mitos"])
    parser.add_argument("--version")
    args = parser.parse_args()

    environment = os.environ.copy()
    if not environment.get("GH_TOKEN") and environment.get("RENOVATE_TOKEN"):
        environment["GH_TOKEN"] = environment["RENOVATE_TOKEN"]
    if args.package == "bun":
        path = Path("data/nix/bun-assets.tsv")
        repository, prefix = "oven-sh/bun", "bun-v"
        versions = Path(".tool-versions")
        version_text = versions.read_text()
        [current] = re.findall(r"^bun (\S+)$", version_text, re.MULTILINE)
        with path.open(newline="") as source:
            assets = {
                platform: f"{archive}.zip"
                for platform, archive, _ in csv.reader(source, BunAssetTSV)
            }
    elif args.package == "mitos":
        path = Path("data/nix/mitos.json")
        repository, prefix = "mitos-editor/mitos", ""
        pin = json.loads(path.read_text())
        current = pin["version"]
        assets = {
            platform: f"mitos-{{version}}-{asset['target']}.tar.xz"
            for platform, asset in pin["assets"].items()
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
        endpoint = ""
    else:
        endpoint = "/latest" if version is None else f"/tags/{prefix}{version}"
    release = json.loads(
        subprocess.check_output(
            ["gh", "api", f"repos/{repository}/releases{endpoint}"],
            env=environment,
        )
    )
    if not endpoint:
        release = next(
            item
            for item in release
            if not item["draft"] and item["tag_name"].startswith("nightly-")
        )
    tag = release["tag_name"]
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

    hashes = {}
    for platform, asset in assets.items():
        filename = asset.format(version=version)
        matches = [entry for entry in release["assets"] if entry["name"] == filename]
        if len(matches) != 1:
            raise ValueError(f"Expected one release asset named {filename}")
        digest = matches[0].get("digest") or ""
        if GITHUB_SHA256_DIGEST.fullmatch(digest):
            raw_hash = bytes.fromhex(digest.removeprefix("sha256:"))
        else:
            # The release API avoids GitHub's unreliable browser download route
            with tempfile.TemporaryDirectory(prefix="dotfiles-binary-") as staging:
                archive = Path(staging) / filename
                subprocess.run(
                    [
                        "gh",
                        "release",
                        "download",
                        tag,
                        "--repo",
                        repository,
                        "--pattern",
                        filename,
                        "--output",
                        str(archive),
                    ],
                    check=True,
                    env=environment,
                )
                with archive.open("rb") as source:
                    raw_hash = hashlib.file_digest(source, "sha256").digest()
        hashes[platform] = raw_hash

    if args.package == "bun":
        output = io.StringIO()
        csv.writer(output, BunAssetTSV).writerows(
            (platform, asset.removesuffix(".zip"), hashes[platform].hex())
            for platform, asset in assets.items()
        )
        write_pin(path, output.getvalue())
        write_pin(
            versions,
            re.sub(r"^bun \S+$", f"bun {version}", version_text, flags=re.MULTILINE),
        )
    else:
        pin["version"] = version
        for platform, digest in hashes.items():
            asset = pin["assets"][platform] if args.package == "mitos" else pin
            asset["hash"] = "sha256-" + base64.b64encode(digest).decode()
        if args.package == "mitos":
            # The nightly archives omit the Linux desktop files
            desktop = {}
            for name in (
                "contrib/Mitos.desktop",
                "contrib/Mitos.appdata.xml",
                "book/theme/favicon.svg",
            ):
                content = subprocess.check_output(
                    [
                        "gh",
                        "api",
                        "-H",
                        "Accept: application/vnd.github.raw+json",
                        f"repos/{repository}/contents/{name}?ref={tag}",
                    ],
                    env=environment,
                )
                digest = hashlib.sha256(content).digest()
                desktop[name] = "sha256-" + base64.b64encode(digest).decode()
            pin["desktop"] = desktop
        write_pin(path, json.dumps(pin, indent=2) + "\n")


if __name__ == "__main__":
    main()
