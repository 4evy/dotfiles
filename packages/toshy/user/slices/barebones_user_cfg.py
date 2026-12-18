#!/usr/bin/env nix
#! nix shell nixpkgs#python315 --command python3.15
# /// script
# requires-python = "==3.15.*"
# dependencies = []
# ///

from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path
from typing import TYPE_CHECKING, Protocol, cast

import tomllib

if TYPE_CHECKING:
    from xwaykeyz.config_api import C, bind, keymap  # ty: ignore[unresolved-import]

    class _NDConfig(Protocol):
        screen_has_focus: bool

    cnfg = cast("_NDConfig", None)
    current_folder_path = ""


# Toshy sets current_folder_path from the keymapper's config path
with (Path(current_folder_path) / "app-classes.toml").open("rb") as _nd_classes_file:
    _nd_classes = tomllib.load(_nd_classes_file)
_nd_filemanager_classes = frozenset(_nd_classes["filemanager"])
_nd_terminal_classes = frozenset(_nd_classes["terminal"])


@dataclass
class _NDEnterState:
    renames_next: bool = True
    last_filemanager_class: str | None = None


_nd_enter = _NDEnterState()


def _nd_wm_class(ctx: object) -> str:
    wm_class = getattr(ctx, "wm_class", "")
    return str(wm_class).casefold() if isinstance(wm_class, str) else ""


def _nd_is_filemanager(ctx: object) -> bool:
    return _nd_wm_class(ctx) in _nd_filemanager_classes


def _nd_is_terminal(ctx: object) -> bool:
    return _nd_wm_class(ctx) in _nd_terminal_classes


def _nd_enter_to_rename(ctx: object) -> object:
    wm_class = _nd_wm_class(ctx)
    if (
        bool(_nd_enter.last_filemanager_class)
        and _nd_enter.last_filemanager_class != wm_class
    ):
        _nd_enter.renames_next = True
        _nd_enter.last_filemanager_class = None

    if _nd_enter.renames_next:
        _nd_enter.renames_next = False
        _nd_enter.last_filemanager_class = wm_class
        return C("F2")

    _nd_enter.renames_next = True
    _nd_enter.last_filemanager_class = None
    return C("Enter")


def _nd_filemanager_passthrough[T](command: T) -> Callable[[object], T]:
    def _command(ctx: object) -> T:
        _nd_enter.renames_next = False
        _nd_enter.last_filemanager_class = _nd_wm_class(ctx)
        return command

    return _command


def _nd_filemanager_reset[T](command: T) -> Callable[[object], T]:
    def _command(_: object) -> T:
        _nd_enter.renames_next = True
        _nd_enter.last_filemanager_class = None
        return command

    return _command


keymap(
    "dotfiles macOS-style navigation",
    {
        C("C-Left"): C("Home"),
        C("C-Right"): C("End"),
        C("C-Up"): C("C-Home"),
        C("C-Down"): C("C-End"),
        C("Shift-C-Left"): C("Shift-Home"),
        C("Shift-C-Right"): C("Shift-End"),
        C("Shift-C-Up"): C("C-Shift-Home"),
        C("Shift-C-Down"): C("C-Shift-End"),
        C("Alt-Left"): [bind, C("C-Left")],
        C("Alt-Right"): [bind, C("C-Right")],
        C("Shift-Alt-Left"): [bind, C("C-Shift-Left")],
        C("Shift-Alt-Right"): [bind, C("C-Shift-Right")],
    },
    when=lambda ctx: cnfg.screen_has_focus and not _nd_is_terminal(ctx),
)

keymap(
    "dotfiles file manager Enter to rename",
    {
        C("Enter"): _nd_enter_to_rename,
        C("C-L"): _nd_filemanager_passthrough([bind, C("C-L")]),
        C("C-F"): _nd_filemanager_passthrough([bind, C("C-F")]),
        C("Esc"): _nd_filemanager_reset(C("Esc")),
    },
    when=lambda ctx: cnfg.screen_has_focus and _nd_is_filemanager(ctx),
)
