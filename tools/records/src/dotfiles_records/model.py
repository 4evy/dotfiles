"""Record schema and collection-wide constraints."""

from typing import Annotated, Literal

import msgspec

from . import RecordsError, require
from .codec import JsonObject, JsonValue

COLLECTION = "t0"
System = Literal["darwin", "linux"]


class Variant(msgspec.Struct, forbid_unknown_fields=True):
    system: System
    body: str
    hostname: Annotated[str, msgspec.Meta(min_length=1)] | msgspec.UnsetType = msgspec.UNSET


class Record(msgspec.Struct, forbid_unknown_fields=True, omit_defaults=True):
    body: str
    paths: Annotated[list[str], msgspec.Meta(min_length=1)]
    systems: list[System]
    private: bool
    executable: bool
    render: bool
    variants: list[Variant] = msgspec.field(default_factory=list)

    @property
    def permissions(self) -> int:
        return 0o700 if self.executable else 0o600

    def metadata(self) -> JsonObject:
        data: JsonObject = msgspec.to_builtins(self)
        del data["body"]
        return data


def validate(items: JsonValue) -> list[Record]:
    if not isinstance(items, list):
        raise RecordsError(f"{COLLECTION} manifest must be an array")
    records: list[Record] = []
    targets: set[str] = set()
    for i, item in enumerate(items):
        label = f"{COLLECTION} record {i:03}"
        try:
            record = msgspec.convert(item, Record)
        except msgspec.ValidationError:
            # Errors can contain private values and arbitrary field names
            raise RecordsError(f"{label} has invalid fields") from None
        for j, path in enumerate(record.paths):
            require(
                "\0" not in path and all(p not in ("", ".", "..") for p in path.split("/")),
                f"{label} invalid field /paths/{j} (check)",
            )
            require(path not in targets, f"{COLLECTION} destinations must be unique")
            targets.add(path)
        require(
            len(set(record.systems)) == len(record.systems),
            f"{label} invalid field /systems (check)",
        )
        selectors = {(v.system, v.hostname) for v in record.variants}
        require(
            len(selectors) == len(record.variants),
            f"{label} has duplicate platform variants",
        )
        records.append(record)
    return records
