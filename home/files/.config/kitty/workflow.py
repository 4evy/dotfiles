from __future__ import annotations

from collections import deque
from typing import TYPE_CHECKING, Literal, Never, TypedDict, cast

from kittens.tui.handler import result_handler
from kitty.fast_data_types import cell_size_for_window
from kitty.layout.splits import Splits

if TYPE_CHECKING:
    from kitty.boss import Boss
    from kitty.window import Window

    class _BossWithHistory(Boss):
        dotfiles_focus_history: FocusHistory


type Edge = Literal["left", "right", "top", "bottom"]
type Direction = Literal["back", "forward"]
OPPOSITE: dict[Edge, Edge] = {
    "left": "right",
    "right": "left",
    "top": "bottom",
    "bottom": "top",
}


class FocusChange(TypedDict):
    focused: bool


class FocusHistory:
    def __init__(self) -> None:
        self.current: int | None = None
        self.back: deque[int] = deque(maxlen=128)
        self.forward: deque[int] = deque(maxlen=128)

    def record(self, window_id: int) -> None:
        if window_id == self.current:
            return
        if self.current is not None:
            self.back.append(self.current)
        self.current = window_id
        self.forward.clear()

    def navigate(self, boss: Boss, direction: Direction) -> None:
        source, destination = self.back, self.forward
        if direction == "forward":
            source, destination = destination, source
        while source:
            target = source.pop()
            if target != self.current and target in boss.window_id_map:
                if self.current is not None:
                    destination.append(self.current)
                self.current = target
                boss.set_active_window(target, switch_os_window_if_needed=True)
                return


def history(boss: Boss) -> FocusHistory:
    # The watcher and kitten load separately but share the Kitty instance
    state = cast("_BossWithHistory", boss)
    if not hasattr(state, "dotfiles_focus_history"):
        state.dotfiles_focus_history = FocusHistory()
    return state.dotfiles_focus_history


def on_focus_change(boss: Boss, window: Window, data: FocusChange) -> None:
    tab = window.tabref()
    if data["focused"] and tab and not tab.overlay_parent(window):
        history(boss).record(window.id)


def resize(window: Window, edge: Edge, percent: int) -> None:
    tab = window.tabref()
    if not tab or not isinstance(layout := tab.current_layout, Splits):
        return
    pair = layout.pair_for_window_edge(
        tab.windows, window.id, edge
    ) or layout.pair_for_window_edge(tab.windows, window.id, OPPOSITE[edge])
    if pair is not None:
        # Move the divider, not the pane, by a fraction of this split's size
        width, height = cell_size_for_window(window.os_window_id)
        size, cell = (pair.width, width) if pair.horizontal else (pair.height, height)
        direction = 1 if edge in ("right", "bottom") else -1
        if pair.move_divider(direction * max(cell, round(size * percent / 100))):
            tab.relayout()


def activity(boss: Boss) -> None:
    entries: list[tuple[tuple[int, int], int, str]] = []
    for window in boss.window_id_map.values():
        status = window.program_status.most_urgent()
        if status is not None and status.state.value != "idle":
            label = " ".join((status.title or window.title).split())
            entries.append(
                (
                    window.program_status.rank(status),
                    window.id,
                    f"{status.state.value}: {label}",
                )
            )

    def focus(window_id: int | str | None) -> None:
        if isinstance(window_id, int):
            boss.set_active_window(window_id, switch_os_window_if_needed=True)

    boss.choose_entry(
        "Program Activity",
        [(window_id, label) for _, window_id, label in sorted(entries, reverse=True)]
        or [(None, "No active programs")],
        focus,
    )


def main(_args: list[str]) -> Never:
    raise SystemExit("Use this kitten from kitty.conf")


@result_handler(no_ui=True)
def handle_result(args: list[str], _answer: object, window_id: int, boss: Boss) -> None:
    window = boss.window_id_map.get(window_id)
    if window is None:
        return
    match args[1:]:
        case ["back" | "forward" as direction, *_]:
            history(boss).navigate(boss, direction)
        case ["resize", "left" | "right" | "top" | "bottom" as edge, percent, *_]:
            resize(window, edge, int(percent))
        case ["activity", *_]:
            activity(boss)
        case ["find", *_] if (pager := window.show_scrollback()) is not None:
            pager.set_user_var("dotfiles_find", "1")
            pager.send_key("/")
