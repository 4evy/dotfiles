import tomllib
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass
from pathlib import Path
from typing import TYPE_CHECKING, Protocol, cast

if TYPE_CHECKING:
    from xwaykeyz.config_api import C as _nd_combo, bind, keymap as _nd_keymap
    from xwaykeyz.lib.key_context import KeyContext
    from xwaykeyz.models.combo import Combo, ComboHint

    type _NDKeyAction = Combo | Sequence[Combo | ComboHint]
    type _NDKeyMapping = _NDKeyAction | Callable[[KeyContext], _NDKeyAction]

    class _NDConfig(Protocol):
        @property
        def screen_has_focus(self) -> bool: ...

    class _NDKeymap(Protocol):
        def __call__(
            self,
            name: str,
            mappings: dict[Combo, _NDKeyMapping],
            *,
            when: Callable[[KeyContext], bool],
        ) -> None: ...

    # Toshy supplies these names before evaluating this slice
    C: Callable[[str], Combo] = _nd_combo
    cnfg = cast("_NDConfig", globals()["cnfg"])
    current_folder_path = cast("str", globals()["current_folder_path"])
    keymap = cast("_NDKeymap", _nd_keymap)


def _nd_class_list(classes: Mapping[str, object], name: str) -> frozenset[str]:
    value = classes[name]
    if not isinstance(value, list) or not all(isinstance(item, str) for item in value):
        raise ValueError(f"app-classes.toml: {name} must be an array of strings")
    return frozenset(cast("list[str]", value))


# Toshy sets current_folder_path from the keymapper's config path
with (Path(current_folder_path) / "app-classes.toml").open("rb") as _nd_classes_file:
    _nd_classes: dict[str, object] = tomllib.load(_nd_classes_file)
_nd_filemanager_classes = _nd_class_list(_nd_classes, "filemanager")
_nd_terminal_classes = _nd_class_list(_nd_classes, "terminal")


@dataclass
class _NDEnterState:
    renames_next: bool = True
    last_filemanager_class: str | None = None


_nd_enter = _NDEnterState()


def _nd_wm_class(ctx: "KeyContext") -> str:
    wm_class: object = getattr(ctx, "wm_class", "")
    return str(wm_class).casefold() if isinstance(wm_class, str) else ""


def _nd_is_filemanager(ctx: "KeyContext") -> bool:
    return _nd_wm_class(ctx) in _nd_filemanager_classes


def _nd_is_terminal(ctx: "KeyContext") -> bool:
    return _nd_wm_class(ctx) in _nd_terminal_classes


def _nd_enter_to_rename(ctx: "KeyContext") -> "Combo":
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


def _nd_filemanager_passthrough[T](command: T) -> Callable[["KeyContext"], T]:
    def _command(ctx: "KeyContext") -> T:
        _nd_enter.renames_next = False
        _nd_enter.last_filemanager_class = _nd_wm_class(ctx)
        return command

    return _command


def _nd_filemanager_reset[T](command: T) -> Callable[["KeyContext"], T]:
    def _command(_: "KeyContext") -> T:
        _nd_enter.renames_next = True
        _nd_enter.last_filemanager_class = None
        return command

    return _command


def _nd_use_macos_navigation(ctx: "KeyContext") -> bool:
    return cnfg.screen_has_focus and not _nd_is_terminal(ctx)


def _nd_use_enter_to_rename(ctx: "KeyContext") -> bool:
    return cnfg.screen_has_focus and _nd_is_filemanager(ctx)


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
    when=_nd_use_macos_navigation,
)

keymap(
    "dotfiles file manager Enter to rename",
    {
        C("Enter"): _nd_enter_to_rename,
        C("C-L"): _nd_filemanager_passthrough([bind, C("C-L")]),
        C("C-F"): _nd_filemanager_passthrough([bind, C("C-F")]),
        C("Esc"): _nd_filemanager_reset(C("Esc")),
    },
    when=_nd_use_enter_to_rename,
)
