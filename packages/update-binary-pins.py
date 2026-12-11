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
    parser.add_argument("package", choices=["bun", "helium-darwin"])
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
    else:
        path = Path("data/nix/helium-darwin.json")
        repository, prefix = "imputnet/helium-macos", ""
        pin = json.loads(path.read_text())
        current = pin["version"]
        assets = {"aarch64-darwin": pin["asset"]}
    version = current if args.version == "skip" else args.version
    endpoint = "latest" if version is None else f"tags/{prefix}{version}"
    release = json.loads(
        subprocess.check_output(
            ["gh", "api", f"repos/{repository}/releases/{endpoint}"],
            env=environment,
        )
    )
    tag = release["tag_name"]
    if not tag.startswith(prefix):
        raise ValueError(f"Unexpected release tag: {tag}")
    if version is None:
        version = tag.removeprefix(prefix)
    elif tag != f"{prefix}{version}":
        raise ValueError(f"Release tag does not match selected version: {tag}")
    if not re.fullmatch(r"[0-9]+(?:\.[0-9]+)+", version):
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
        pin["hash"] = "sha256-" + base64.b64encode(hashes["aarch64-darwin"]).decode()
        write_pin(path, json.dumps(pin, indent=2) + "\n")


if __name__ == "__main__":
    main()
