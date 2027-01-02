"""Strict input and deterministic UTF-8 output for private JSON files."""

import json
import re
from collections.abc import Sequence
from pathlib import Path
from typing import Never

import msgspec

from . import RecordsError
from .files import read_text

type JsonValue = str | int | float | bool | None | list[JsonValue] | JsonObject
type JsonObject = dict[str, JsonValue]


def unique_object[T](pairs: list[tuple[str, T]]) -> dict[str, T]:
    result = dict(pairs)
    if len(result) != len(pairs):
        raise ValueError
    return result


def reject_constant(_: str) -> Never:
    raise ValueError


def check_unicode(value: JsonValue) -> None:
    # JSON escapes can introduce unpaired surrogates even in valid UTF-8
    if isinstance(value, str):
        if re.search(r"[\ud800-\udfff]", value):
            raise ValueError
    elif isinstance(value, list):
        for item in value:
            check_unicode(item)
    elif isinstance(value, dict):
        for key, item in value.items():
            check_unicode(key)
            check_unicode(item)


def parse_json(content: str, label: str) -> JsonValue:
    try:
        value: JsonValue = json.loads(
            content, object_pairs_hook=unique_object, parse_constant=reject_constant
        )
        check_unicode(value)
        return value
    except ValueError, RecursionError:
        raise RecordsError(f"{label} is not valid UTF-8 JSON") from None


def read_object(path: Path, label: str) -> JsonObject:
    value = parse_json(read_text(path, label), label)
    if not isinstance(value, dict):
        raise RecordsError(f"{label} must be an object")
    return value


def encode(
    value: JsonValue | msgspec.Struct | Sequence[msgspec.Struct], *, pretty: bool = False
) -> str:
    data = msgspec.json.encode(value, order="sorted")
    return (msgspec.json.format(data) if pretty else data).decode()
