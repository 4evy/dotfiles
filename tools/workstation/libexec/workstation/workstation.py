#!/usr/bin/env nix
#! nix shell nixpkgs#python315 --command python3.15
# /// script
# requires-python = "==3.15.*"
# dependencies = []
# ///

import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from string import Template

ROOT = Path(__file__).resolve().parent
# Installed commands keep all resources together; the checkout shares the palette
if (ROOT / "assets").is_dir():
    ASSETS = ROOT / "assets"
    PALETTE = ROOT
else:
    ASSETS = ROOT.parents[1] / "assets"
    PALETTE = ROOT.parents[3] / "home/theme/palette"
CONFIG = Path(
    os.environ.get(
        "XDG_CONFIG_HOME",
        Path.home()
        / ("Library/Application Support" if sys.platform == "darwin" else ".config"),
    )
)


def usage_error(message):
    print(f"{command}: {message}", file=sys.stderr)
    raise SystemExit(64)


def update(path, text, mode=0o644):
    data = text.encode()
    if path.is_file() and path.read_bytes() == data:
        if path.stat().st_mode & 0o7777 != mode:
            path.chmod(mode)
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=path.parent) as stage:
        tmp = Path(stage) / "file"
        tmp.write_bytes(data)
        tmp.chmod(mode)
        tmp.replace(path)


def enable(settings, key, path):
    value = settings.get(key, False)
    if value not in (0, 1) and not (
        isinstance(value, str)
        and re.fullmatch(r"[01tfyn]|on|off|true|false|yes|no", value, re.IGNORECASE)
    ):
        raise ValueError(f"Invalid Discord settings JSON: {path}")
    settings[key] = True


def discord(args):
    if sys.platform == "darwin":
        raise ValueError("Discord on macOS is managed by Nixcord")
    state = Path(os.environ.get("XDG_STATE_HOME", Path.home() / ".local/state"))
    for profile in (
        Path("/run/current-system/sw"),
        state / "hjem/standalone/current-profile",
        Path.home() / ".nix-profile",
    ):
        executable = profile / "bin/Discord"
        if executable.is_file() and os.access(executable, os.X_OK):
            break
    else:
        if "--configure-only" in args:
            return
        raise ValueError("Nix-managed Discord was not found, run just nix")

    path = CONFIG / "discord/settings.json"
    settings = json.loads(path.read_bytes()) if path.exists() else {}
    if not isinstance(settings, dict) or isinstance(
        settings.get("chromiumSwitches"), list
    ):
        raise TypeError(f"Invalid Discord settings JSON: {path}")
    if not isinstance(settings.get("chromiumSwitches"), dict):
        settings["chromiumSwitches"] = {}
    enable(settings, "enableHardwareAcceleration", path)
    enable(
        settings,
        "DANGEROUS_ENABLE_DEVTOOLS_ONLY_ENABLE_IF_YOU_KNOW_WHAT_YOURE_DOING",
        path,
    )
    enable(settings["chromiumSwitches"], "force_high_performance_gpu", path)
    update(
        path,
        json.dumps(settings, indent=2, ensure_ascii=False, allow_nan=False) + "\n",
        0o600,
    )
    if "--configure-only" not in args:
        flags = CONFIG / "discord-flags.conf"
        options = (
            shlex.split(flags.read_text(), comments=True) if flags.exists() else []
        )
        os.execv(executable, [str(executable), *options, *args])


def desktop(operation):
    # Nix supplies GJS with the Flatpak typelibs, Spectrum uses the system GJS
    gjs = ROOT / "gjs"
    return [gjs if gjs.exists() else "gjs", ASSETS / "linux/desktop.gjs", operation]


def gnome(args):
    if set(args) - {"--once", "--watch"} or len(set(args)) > 1:
        usage_error("Use either --once or --watch")
    palette = json.loads((PALETTE / "palette.json").read_bytes())["catppuccin_custom"]
    gtk = ASSETS / "desktop/gtk"
    gtk3 = Template((gtk / "legacy.css.in").read_text())
    gtk4 = Template((gtk / "gtk.css.in").read_text())

    def apply(scheme):
        colors = palette["dark" if scheme.strip() == "prefer-dark" else "light"]
        if not all(re.fullmatch(r"#[\da-fA-F]{6}", color) for color in colors.values()):
            raise ValueError("Invalid GTK palette")
        legacy = gtk3.substitute(colors)
        modern = gtk4.substitute(colors, legacy=legacy)
        update(CONFIG / "gtk-3.0/catppuccin-custom-accent.css", legacy)
        update(CONFIG / "gtk-4.0/catppuccin-custom-accent.css", modern)

    argv = desktop("watch-theme" if "--watch" in args else "theme")
    if not shutil.which(argv[0]):
        return apply("default")
    with subprocess.Popen(argv, stdout=subprocess.PIPE, text=True) as child:
        try:
            for scheme in child.stdout:
                apply(scheme)
            return child.wait()
        finally:
            if child.poll() is None:
                child.terminate()


def audit(args):
    if args:
        usage_error("Expected no arguments")
    os.execlp(
        "bash",
        "bash",
        ASSETS / "linux/audit.sh",
        json.dumps(os.getloadavg(), separators=(",", ":")),
        *desktop("flatpak-runtimes"),
    )


def terminal(args):
    if args:
        usage_error("Expected no arguments")
    if sys.platform == "darwin":
        os.execl(
            "/usr/bin/osascript",
            "osascript",
            "-l",
            "JavaScript",
            ROOT / "terminal.jxa",
            ROOT,
            PALETTE,
        )


def diff(args):
    from jj_diff import render

    return render(args, usage_error)


COMMANDS = {
    "desktop-perf-audit": (audit, ""),
    "discord-equicord": (discord, " [--configure-only] [DISCORD_ARGUMENTS...]"),
    "gnome-catppuccin-custom-accent": (gnome, " [--once|--watch]"),
    "jj-diff": (diff, " patch|stat LEFT RIGHT DOTFILES_REPOSITORY WIDTH"),
    "terminal-catppuccin-custom": (terminal, ""),
}

if __name__ == "__main__":
    command, *args = sys.argv
    command = Path(command).name
    if command not in COMMANDS:
        if not args or args[0] in ("--help", "-h"):
            print("Usage: workstation COMMAND [ARGUMENTS...]", *COMMANDS, sep="\n")
            sys.exit(0)
        if args[0] not in COMMANDS:
            usage_error(f"Unknown command: {args[0]}")
        command = args.pop(0)
    run, usage = COMMANDS[command]
    if "--help" in args or "-h" in args:
        print(f"Usage: {command}{usage}")
        sys.exit(0)
    try:
        sys.exit(run(args))
    except (
        OSError,
        ValueError,
        TypeError,
        KeyError,
        subprocess.CalledProcessError,
    ) as error:
        print(f"{command}: {error}", file=sys.stderr)
        sys.exit(2 if command == "jj-diff" else 1)
