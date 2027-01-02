import json
import os
from collections.abc import Sequence
from typing import TYPE_CHECKING, Protocol, cast

if TYPE_CHECKING:
    from xwaykeyz.config_api import devices_api as _nd_devices_api
    from xwaykeyz.config_api import timeouts as _nd_timeouts

    class _NDDevicesAPI(Protocol):
        def __call__(
            self, *, only_devices: list[str], ignore_devices: list[str]
        ) -> None: ...

    class _NDTimeouts(Protocol):
        def __call__(self, *, suspend: float) -> None: ...

    # Toshy supplies these functions through the keymapper API slice
    devices_api: _NDDevicesAPI = _nd_devices_api
    timeouts: _NDTimeouts = _nd_timeouts


_ND_UNFILTERED_DEVICE_VALUES = frozenset({"all", "auto", "none"})


def _nd_env_list(name: str, default: Sequence[str] = ()) -> list[str]:
    value = os.environ.get(name)
    if value is None:
        return list(default)

    value = value.strip()
    if not value or value.casefold() in _ND_UNFILTERED_DEVICE_VALUES:
        return []

    if value.startswith("["):
        parsed: object = json.loads(value)
        if not isinstance(parsed, list) or not all(
            isinstance(item, str) for item in parsed
        ):
            raise ValueError(f"{name} must be a JSON array of strings")
        return cast("list[str]", parsed)

    return [line.strip() for line in value.splitlines() if line.strip()]


# Override only the values dotfiles owns in Toshy's user extension point
timeouts(suspend=1)
devices_api(
    only_devices=_nd_env_list(
        "DOTFILES_TOSHY_ONLY_DEVICES",
        default=("/run/kanata-main/main",),
    ),
    ignore_devices=_nd_env_list("DOTFILES_TOSHY_IGNORE_DEVICES"),
)
