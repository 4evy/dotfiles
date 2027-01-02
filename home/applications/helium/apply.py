#!/usr/bin/env -S uv run --no-project --script
# /// script
# requires-python = "==3.15.*"
# dependencies = ["msgspec==0.23.0"]
# ///

import argparse
import filecmp
import http.client
import os
import subprocess
import sys
import tempfile
import tomllib
import urllib.request
from pathlib import Path
from string import Template
from typing import Literal, TypedDict

import msgspec

AVATAR_SIZE_PX = 256
AVATAR_GEOMETRY = f"{AVATAR_SIZE_PX}x{AVATAR_SIZE_PX}"

type Platform = Literal["macos", "linux"]


class PrivatePayload(TypedDict, total=False):
    cookie_allowlist: list[str]
    extension_values: dict[str, str]


# Validate only the settings this reconciler reads
class ProfilePath(msgspec.Struct):
    profile_dir: str


class BrowserPaths(msgspec.Struct):
    paths: dict[str, ProfilePath]


class WrapperConfig(msgspec.Struct):
    browser: BrowserPaths


class PrivateConfig(msgspec.Struct):
    allowlist: list[str] | None = msgspec.field(
        name="chromium-cookie-allowed-for-urls", default=None
    )


def update_avatar(profile: Path) -> None:
    url = f"https://avatars.githubusercontent.com/4evy?s={AVATAR_SIZE_PX}"
    try:
        with urllib.request.urlopen(url, timeout=120) as response:
            contents = response.read()
    except (OSError, http.client.HTTPException) as error:
        print(f"Skipping Helium avatar update: {error}", file=sys.stderr)
        return

    with tempfile.TemporaryDirectory(dir=profile, prefix=".avatar.") as temporary:
        original = Path(temporary) / "avatar"
        png = original.with_suffix(".png")
        original.write_bytes(contents)
        subprocess.run(
            [
                "magick",
                original,
                "-auto-orient",
                "-strip",
                "-resize",
                f"{AVATAR_GEOMETRY}^",
                "-gravity",
                "center",
                "-extent",
                AVATAR_GEOMETRY,
                f"PNG:{png}",
            ],
            check=True,
        )
        target = profile / "Custom Avatar Picture.png"
        if not target.exists() or not filecmp.cmp(target, png, shallow=False):
            png.replace(target)


def private_payload(root: Path, platform: Platform) -> bytes:
    env = None
    if platform == "macos":
        env = dict(
            os.environ,
            SOPS_AGE_KEY_CMD=str(root / "home/files/.local/lib/sops/sops.sh"),
        )
    decrypted = subprocess.run(
        ["sops", "decrypt", "--output-type", "json", root / "secrets/secrets.yaml"],
        env=env,
        stdout=subprocess.PIPE,
        check=True,
    )
    try:
        private = msgspec.json.decode(decrypted.stdout, type=PrivateConfig)
    except msgspec.DecodeError:
        # Decoder errors can contain private values or field names
        raise RuntimeError("Invalid Helium private configuration") from None

    payload: PrivatePayload = {}
    if private.allowlist:
        payload["cookie_allowlist"] = private.allowlist
    if os.environ.get("OP_ACCOUNT"):
        token = subprocess.run(
            ["op", "read", "op://Private/Refined GitHub/token"],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            check=False,
        )
        if token.returncode == 0:
            value = token.stdout.decode("utf-8", errors="replace").strip()
            if value:
                payload["extension_values"] = {"refined-github-personal-token": value}
    return msgspec.json.encode(payload)


def profile_template(config: Path, platform: Platform) -> str | None:
    with config.open("rb") as file:
        settings = msgspec.convert(tomllib.load(file), type=WrapperConfig)
    entry = settings.browser.paths.get(platform)
    return entry.profile_dir if entry is not None else None


def profile_available(platform: Platform) -> bool:
    process = (
        [
            "-f",
            (
                "^/Applications/(Nix Apps/)?Helium[.]app"
                "/Contents/MacOS/Helium([[:space:]]|$)"
            ),
        ]
        if platform == "macos"
        else ["-x", "helium"]
    )
    result = subprocess.run(
        ["pgrep", *process],
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        check=False,
    )
    if result.returncode not in (0, 1):
        raise RuntimeError("Could not inspect Helium processes")
    return result.returncode == 1


def apply() -> None:
    app_dir = Path(__file__).resolve().parent
    config = app_dir / "config.toml"
    platform: Platform = "macos" if sys.platform == "darwin" else "linux"
    template = profile_template(config, platform)
    if not template:
        raise RuntimeError(f"Missing Helium {platform} profile path")
    home = Path.home()
    config_home = Path(os.environ.get("XDG_CONFIG_HOME") or home / ".config")
    data_home = Path(os.environ.get("XDG_DATA_HOME") or home / ".local/share")
    install_dir = data_home / "dotfiles/helium"
    try:
        profile = Path(
            Template(template).substitute(
                home=home, config_home=config_home, data_home=data_home
            )
        )
    except (KeyError, ValueError) as error:
        raise RuntimeError(f"Invalid Helium profile path template: {error}") from error

    # Tweezle needs its previous ownership record to update existing definitions
    ledger = Path("dotfiles/helium/extensions/external-definitions.json")
    cache_home = Path(os.environ.get("XDG_CACHE_HOME") or home / ".cache")
    previous, current = cache_home / ledger, data_home / ledger
    if not current.exists() and previous.exists():
        current.parent.mkdir(parents=True, exist_ok=True)
        previous.copy(current)

    profile.mkdir(parents=True, exist_ok=True)
    # Chromium can keep reading the old image while we replace it atomically
    update_avatar(profile)

    apply_profile = profile_available(platform)
    if apply_profile:
        payload = private_payload(app_dir.parents[2], platform)
    else:
        print("Helium is running, skipping profile preferences")
        payload = None

    subprocess.run(
        [
            "tweezle",
            "apply",
            config,
            "--platform",
            platform,
            "--install-dir",
            install_dir,
            "--bin-dir",
            home / ".local/bin",
            *(["--input", "-"] if apply_profile else ["--no-profile"]),
        ],
        input=payload,
        stdout=subprocess.DEVNULL,
        check=True,
    )


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Apply Helium launcher and profile settings",
        suggest_on_error=True,
    )
    parser.parse_args()
    try:
        apply()
    except (
        OSError,
        RuntimeError,
        subprocess.CalledProcessError,
        tomllib.TOMLDecodeError,
        msgspec.ValidationError,
    ) as error:
        parser.exit(1, f"{parser.prog}: {error}\n")


if __name__ == "__main__":
    main()
