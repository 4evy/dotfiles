#!/usr/bin/env nix
#! nix shell nixpkgs#python315 --command python3.15
# /// script
# requires-python = "==3.15.*"
# dependencies = []
# ///

"""Expire reproducible downloads and dated development tools on this Mac."""

import argparse
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

HOME = Path.home()
OMP = HOME / ".cache/ai-tools/omp"
NIXCORD = HOME / "Library/Caches/nixcord"
RUSTUP = Path("/opt/homebrew/bin/rustup")
DAY = 86400


def cache_candidates():
    marker = OMP / "last-working"
    cli = Path("runtime/packages/coding-agent/src/cli.ts")
    if marker.is_file() and OMP.resolve() == OMP:
        current = Path(marker.read_text().strip())
        runtimes = []
        for path in OMP.iterdir():
            if path.is_symlink() or not path.is_dir():
                continue
            if re.fullmatch(r"[a-f0-9]{64}", path.name) and (path / cli).is_file():
                runtimes.append(path)
            elif (
                re.fullmatch(r"[a-f0-9]{64}\.[a-zA-Z0-9]{6}", path.name)
                and path.stat().st_mtime < time.time() - 7 * DAY
            ):
                yield path
        # Preserve the last successful launch and the newest other runtime
        if current in [path / cli for path in runtimes]:
            others = [path for path in runtimes if path / cli != current]
            yield from sorted(others, key=lambda p: p.stat().st_mtime, reverse=True)[1:]

    if NIXCORD.resolve() != NIXCORD:
        return
    for work in NIXCORD.glob("discord.??????"):
        if work.is_symlink() or not (work / "verified.log").is_file():
            continue
        if work.stat().st_mtime > time.time() - DAY:
            continue
        for path in work.iterdir():
            if (
                re.fullmatch(
                    r"(?:(?:app|phoenix)-(?:linux|osx)-(?:arm64|x64|universal)|web)"
                    r"-(?:stable|ptb|canary|development)",
                    path.name,
                )
                and path.is_dir()
                and not path.is_symlink()
            ):
                yield path


def unused_nightlies():
    developer = HOME / "Developer"
    if not developer.is_dir() or not RUSTUP.is_file():
        return
    # Fail closed if any project pins or rustup overrides cannot be read
    pins = subprocess.run(
        [
            "/opt/homebrew/bin/rg",
            "--hidden",
            "--no-ignore",
            "--only-matching",
            "--no-filename",
            "--glob",
            "rust-toolchain*",
            "--glob",
            "*.{toml,sh,nix,yaml,yml,just}",
            "--glob",
            "!.git",
            "--glob",
            "!.jj",
            "--glob",
            "!.cache",
            "--glob",
            "!node_modules",
            "--glob",
            "!target",
            r"nightly-\d{4}-\d{2}-\d{2}",
            str(developer),
        ],
        capture_output=True,
        text=True,
        check=False,
    )
    if pins.returncode not in (0, 1):
        sys.stderr.write(pins.stderr)
        pins.check_returncode()
    overrides = subprocess.check_output([RUSTUP, "override", "list"], text=True)
    installed = subprocess.check_output([RUSTUP, "toolchain", "list"], text=True)
    for name in installed.splitlines():
        # Active and default toolchains have a suffix and never match
        if re.fullmatch(r"nightly-\d{4}-\d{2}-\d{2}-aarch64-apple-darwin", name):
            path = HOME / ".rustup/toolchains" / name
            channel = name.removesuffix("-aarch64-apple-darwin")
            if channel in pins.stdout or channel in overrides:
                continue
            if path.is_dir() and path.stat().st_mtime < time.time() - 14 * DAY:
                yield path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--apply", action="store_true")
    args = parser.parse_args()
    if sys.platform != "darwin" or os.getuid() == 0:
        parser.error("Run as the macOS user")
    candidates = list(cache_candidates())
    nightlies = list(unused_nightlies())
    if not candidates and not nightlies:
        return
    files = subprocess.check_output(
        ["/usr/sbin/lsof", "-nP", "-u", str(os.getuid()), "-Fn"],
        text=True,
        errors="replace",
    ).splitlines()
    for path in candidates + nightlies:
        if any(line == f"n{path}" or line.startswith(f"n{path}/") for line in files):
            continue
        print(path)
        if args.apply:
            if path in nightlies:
                subprocess.run(
                    [RUSTUP, "toolchain", "uninstall", path.name], check=True
                )
            else:
                shutil.rmtree(path)


if __name__ == "__main__":
    main()
