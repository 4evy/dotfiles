"""Strict input and deterministic UTF-8 output for private JSON files."""

import json
import re
from pathlib import Path

import msgspec

from . import RecordsError, require
from .files import read_text


def unique_object(pairs):
    result = dict(pairs)
    if len(result) != len(pairs):
        raise ValueError
    return result


def reject_constant(_):
    raise ValueError


def check_unicode(value):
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


def parse_json(content, label):
    try:
        value = json.loads(content, object_pairs_hook=unique_object, parse_constant=reject_constant)
        check_unicode(value)
        return value
    except ValueError, RecursionError:
        raise RecordsError(f"{label} is not valid UTF-8 JSON") from None


def read_object(path: Path, label: str) -> dict:
    value = parse_json(read_text(path, label), label)
    require(isinstance(value, dict), f"{label} must be an object")
    return value


def encode(value, *, pretty=False) -> str:
    data = msgspec.json.encode(value, order="sorted")
    return (msgspec.json.format(data) if pretty else data).decode()
