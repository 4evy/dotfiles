from collections import deque

from kittens.tui.handler import result_handler
from kitty.fast_data_types import cell_size_for_window
from kitty.layout.splits import Splits

OPPOSITE = {"left": "right", "right": "left", "top": "bottom", "bottom": "top"}


class FocusHistory:
    def __init__(self):
        self.current = None
        self.back = deque(maxlen=128)
        self.forward = deque(maxlen=128)

    def record(self, window_id):
        if window_id == self.current:
            return
        if self.current is not None:
            self.back.append(self.current)
        self.current = window_id
        self.forward.clear()

    def navigate(self, boss, direction):
        source, destination = self.back, self.forward
        if direction == "forward":
            source, destination = destination, source
        while source:
            target = source.pop()
            if target != self.current and target in boss.window_id_map:
                destination.append(self.current)
                self.current = target
                boss.set_active_window(target, switch_os_window_if_needed=True)
                return


def history(boss):
    # The watcher and kitten load separately but share the Kitty instance
    if not hasattr(boss, "dotfiles_focus_history"):
        boss.dotfiles_focus_history = FocusHistory()
    return boss.dotfiles_focus_history


def on_focus_change(boss, window, data):
    tab = window.tabref()
    if data["focused"] and tab and not tab.overlay_parent(window):
        history(boss).record(window.id)


def resize(window, edge, percent):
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


def activity(boss):
    entries = []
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

    def focus(window_id):
        if isinstance(window_id, int):
            boss.set_active_window(window_id, switch_os_window_if_needed=True)

    boss.choose_entry(
        "Program Activity",
        [(window_id, label) for _, window_id, label in sorted(entries, reverse=True)]
        or [(None, "No active programs")],
        focus,
    )


def main(_args):
    raise SystemExit("Use this kitten from kitty.conf")


@result_handler(no_ui=True)
def handle_result(args, _answer, window_id, boss):
    window = boss.window_id_map.get(window_id)
    if window is None:
        return
    action, *params = args[1:]
    if action in ("back", "forward"):
        history(boss).navigate(boss, action)
    elif action == "resize":
        resize(window, params[0], int(params[1]))
    elif action == "activity":
        activity(boss)
    elif action == "find" and (pager := window.show_scrollback()) is not None:
        pager.set_user_var("dotfiles_find", "1")
        pager.send_key("/")
