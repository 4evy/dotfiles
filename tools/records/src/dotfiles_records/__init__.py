"""Manage encrypted dotfile records."""


class RecordsError(Exception):
    """Only these diagnostics are safe to display for private data."""


def require(condition: object, message: str) -> None:
    if not condition:
        raise RecordsError(message)
