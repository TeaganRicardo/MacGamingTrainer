"""Read HXS v1 documents and replace typed leaves without reserializing the graph."""

from __future__ import annotations

import struct
from dataclasses import dataclass
from typing import Any

from .save_container import SaveFormatError

# Property tags from hxbit's Schema.PropType. Tag zero denotes a null descriptor.
(
    NONE,
    INT,
    FLOAT,
    BOOL,
    STRING,
    BYTES,
    SERIALIZABLE,
    ENUM,
    MAP,
    ARRAY,
    OBJECT,
    ALIAS,
    VECTOR,
    NULLABLE,
    UNKNOWN,
    DYNAMIC,
    INT64,
    FLAGS,
    CUSTOM,
    INTERFACE,
    OLD_STRUCT,
    CDB_ALIAS,
    NO_SAVE,
    STRUCT,
) = range(24)

_PRIMITIVES = (INT, FLOAT, BOOL, INT64, FLAGS)
_LIMIT = 200_000
_DEPTH = 96


@dataclass(frozen=True)
class Property:
    kind: int
    argument: Any = None


@dataclass(frozen=True)
class Value:
    kind: int
    start: int
    end: int
    data: Any


@dataclass
class Instance:
    class_name: str
    fields: dict[str, Value]


def encode_int(value: int) -> bytes:
    if 0 <= value < 128:
        return bytes((value,))
    return b"\x80" + struct.pack("<i", value)


def encode_string(value: str | None) -> bytes:
    if value is None:
        return b"\0"
    encoded = value.encode("utf-8")
    return encode_int(len(encoded) + 1) + encoded


def class_hash(name: str) -> int:
    value = 1
    for char in name:
        value = (value * 223 + ord(char)) & 0x3FFFFFFF
    return 1 + value % 65423


def encode_leaf(node: Value, value: object) -> bytes:
    if node.kind in (INT, FLAGS) and type(value) is int and -(2**31) <= value < 2**31:
        return encode_int(value)
    if node.kind == INT64 and type(value) is int and -(2**63) <= value < 2**63:
        return struct.pack("<q", value)
    if node.kind == BOOL and type(value) is bool:
        return bytes((value,))
    if (
        node.kind == FLOAT
        and isinstance(value, (float, int))
        and type(value) is not bool
        and abs(value) <= 3.4028234e38
    ):
        return struct.pack("<f", value)
    if node.kind == STRING and (value is None or isinstance(value, str)):
        return encode_string(value)
    raise SaveFormatError("Edited value does not match the save field type.")


def patch(raw: bytes, replacements: list[tuple[Value, bytes]]) -> bytes:
    pieces: list[bytes] = []
    cursor = 0
    for node, replacement in sorted(replacements, key=lambda row: row[0].start):
        if not cursor <= node.start < node.end <= len(raw):
            raise SaveFormatError("Overlapping or missing HXS field.")
        pieces.extend((raw[cursor : node.start], replacement))
        cursor = node.end
    pieces.append(raw[cursor:])
    return b"".join(pieces)


class Reader:
    def __init__(self, data: bytes) -> None:
        self.data = data
        self.pos = 0

    def take(self, size: int) -> bytes:
        end = self.pos + size
        if size < 0 or end > len(self.data):
            raise SaveFormatError("Truncated HXS field.")
        result = self.data[self.pos : end]
        self.pos = end
        return result

    def byte(self) -> int:
        return self.take(1)[0]

    def number(self, fmt: str) -> int | float:
        return struct.unpack(fmt, self.take(struct.calcsize(fmt)))[0]

    def integer(self) -> int:
        lead = self.byte()
        return int(self.number("<i")) if lead == 128 else lead

    def count(self) -> int:
        count = self.integer()
        if not 0 <= count <= _LIMIT:
            raise SaveFormatError("Invalid HXS collection length.")
        return count

    def string(self) -> str | None:
        size = self.integer()
        if size == 0:
            return None
        try:
            return self.take(size - 1).decode("utf-8")
        except UnicodeDecodeError as error:
            raise SaveFormatError("Invalid HXS text.") from error

    def name(self) -> str:
        name = self.string()
        if not name:
            raise SaveFormatError("Missing HXS identifier.")
        return name

    def property(self, depth: int = 0) -> Property:
        if depth >= _DEPTH:
            raise SaveFormatError("HXS property nesting is too deep.")
        kind = self.byte()
        descend = depth + 1
        if kind in (SERIALIZABLE, ENUM, INTERFACE, STRUCT):
            return Property(kind, self.name())
        if kind in (ARRAY, ALIAS, VECTOR, NULLABLE, FLAGS, CDB_ALIAS, NO_SAVE):
            return Property(kind, self.property(descend))
        if kind == MAP:
            return Property(kind, (self.property(descend), self.property(descend)))
        if kind == OBJECT:
            fields = []
            for index in range(self.count() - 1):
                descriptor = self.count() - 1
                if descriptor < 0:
                    fields.append((str(index), Property(STRING)))
                    continue
                name = self.name() if descriptor & 1 else str(index)
                self.byte()  # Property optional flag. Presence bits follow the wire type.
                child = self.property(descend) if descriptor & 2 else Property(STRING)
                fields.append((name, child))
            return Property(kind, tuple(fields))
        if kind == OLD_STRUCT:
            name = self.name()
            fields = []
            for _ in range(self.count() - 1):
                fields.append((self.name(), self.property(descend)))
            return Property(kind, (name, tuple(fields)))
        if kind in (NONE, INT, FLOAT, BOOL, STRING, BYTES, UNKNOWN, DYNAMIC, INT64, CUSTOM):
            return Property(kind)
        raise SaveFormatError(f"Unsupported HXS property tag {kind}.")


def _is_nullable(prop: Property) -> bool:
    while prop.kind in (ALIAS, CDB_ALIAS, NO_SAVE):
        prop = prop.argument
    return prop.kind not in _PRIMITIVES


def _enum_property(spec: dict[str, Any]) -> Property:
    name = spec["type"]
    if name in {"Array", "Null", "Vector"}:
        return Property({"Array": ARRAY, "Null": NULLABLE, "Vector": VECTOR}[name], _enum_property(spec["payload"]))
    if name in {"Serializable", "Enum"}:
        return Property({"Serializable": SERIALIZABLE, "Enum": ENUM}[name], spec["name"])
    primitive = {"Int": INT, "String": STRING, "Bool": BOOL, "Float": FLOAT, "Int64": INT64}
    if name in primitive:
        return Property(primitive[name])
    raise SaveFormatError(f"Unsupported HXS enum argument type {name}.")


class Document(Reader):
    def __init__(
        self,
        raw: bytes,
        root_classes: tuple[str, ...],
        enums: dict[str, list[list[dict[str, Any]]]],
        *,
        root_prefix: tuple[tuple[str, Property], ...] = (),
    ) -> None:
        super().__init__(raw)
        self.enums = enums
        self.schemas: dict[str, tuple[tuple[str, Property], ...]] = {}
        self.runtime_classes: dict[int, str] = {}
        self.instances: dict[int, Instance] = {}
        self.value_count = 0
        if self.string() != "HXS" or self.byte() != 1:
            raise SaveFormatError("Unsupported HXS format.")
        names = []
        while (name := self.string()) is not None:
            if not name or name in self.schemas:
                raise SaveFormatError("Duplicate or empty HXS class name.")
            self.take(6)  # saved class index (u16 BE) and schema CRC (u32 LE)
            names.append(name)
            self.schemas[name] = ()
            self.runtime_classes[class_hash(name)] = name
        schema_size = self.integer()
        schema = Reader(self.take(schema_size))
        for name in names:
            schema.integer()  # Schema object ID
            schema.integer()  # schema class ID
            field_names = [schema.name() for _ in range(schema.count() - 1)]
            field_types = [schema.property() for _ in range(schema.count() - 1)]
            if len(field_names) != len(field_types) or len(set(field_names)) != len(field_names):
                raise SaveFormatError("Invalid HXS class field table.")
            self.schemas[name] = tuple(zip(field_names, field_types))
        if schema.pos != len(schema.data):
            raise SaveFormatError("Incomplete HXS schema.")
        self.roots: tuple[Instance, ...]
        if root_prefix:
            (root_class,) = root_classes
            if self.schemas.get(root_class, ())[: len(root_prefix)] != root_prefix:
                raise SaveFormatError(f"Unrecognized HXS root prefix for {root_class}.")
            root = self._instance(self.integer(), root_class, 0, fields=root_prefix)
            if root is None:
                raise SaveFormatError(f"Missing HXS root object for {root_class}.")
            self.roots = (root,)
            return
        roots = []
        for root_class in root_classes:
            root = self._instance(self.integer(), root_class, 0)
            if root is None:
                raise SaveFormatError(f"Missing HXS root object for {root_class}.")
            roots.append(root)
        self.roots = tuple(roots)
        if self.pos != len(raw) and any(raw[self.pos :]):
            raise SaveFormatError("Unrecognized bytes follow the HXS root.")

    def _instance(
        self, uid: int, class_name: str, depth: int, *, fields: tuple[tuple[str, Property], ...] | None = None
    ) -> Instance | None:
        if uid == 0:
            return None
        if uid < 0 or class_name not in self.schemas:
            raise SaveFormatError(f"Unknown HXS object class {class_name}.")
        if uid in self.instances:
            instance = self.instances[uid]
            if instance.class_name != class_name:
                raise SaveFormatError("An HXS reference has an unexpected class.")
            return instance
        instance = Instance(class_name, {})
        self.instances[uid] = instance
        for name, prop in self.schemas[class_name] if fields is None else fields:
            if prop.kind != NO_SAVE:
                instance.fields[name] = self._value(prop, depth + 1)
        return instance

    def _enum(self, name: str, depth: int) -> object:
        constructor = self.byte() - 1
        if constructor == -1:
            return None
        layouts = self.enums.get(name)
        if layouts is None or constructor >= len(layouts):
            raise SaveFormatError(f"Unknown HXS enum constructor {name}[{constructor}].")
        return tuple(self._value(_enum_property(spec), depth) for spec in layouts[constructor])

    def _value(self, prop: Property, depth: int) -> Value:
        self.value_count += 1
        if depth >= _DEPTH or self.value_count > _LIMIT:
            raise SaveFormatError("HXS object graph exceeds the supported size.")
        pos = self.pos
        kind, arg = prop.kind, prop.argument
        value: Any
        if kind in (INT, FLAGS):
            value = self.integer()
        elif kind == INT64:
            value = self.number("<q")
        elif kind == FLOAT:
            value = self.number("<f")
        elif kind == BOOL:
            value = bool(self.byte())
        elif kind == STRING:
            value = self.string()
        elif kind == BYTES:
            size = self.integer()
            value = self.take(size - 1) if size else None
        elif kind in (ALIAS, CDB_ALIAS):
            return self._value(arg, depth + 1)
        elif kind == NULLABLE:
            value = self._value(arg, depth + 1) if self.byte() else None
        elif kind in (ARRAY, VECTOR):
            count = self.count()
            value = tuple(self._value(arg, depth + 1) for _ in range(count - 1)) if count else None
        elif kind == MAP:
            count = self.count()
            value = tuple((self._value(arg[0], depth + 1), self._value(arg[1], depth + 1)) for _ in range(count - 1))
        elif kind == OBJECT:
            value = self._inline_object(arg, depth)
        elif kind == SERIALIZABLE:
            value = self._instance(self.integer(), arg, depth)
        elif kind == INTERFACE:
            uid = self.integer()
            if uid in self.instances:
                value = self.instances[uid]
            else:
                value = self._instance(uid, self.runtime_classes.get(int(self.number(">H")), "") if uid else "", depth)
        elif kind == ENUM:
            value = self._enum(arg, depth + 1)
        else:
            raise SaveFormatError(f"Unsupported value tag {kind} at HXS offset {pos}.")
        return Value(kind, pos, self.pos, value)

    def _inline_object(self, properties: tuple[tuple[str, Property], ...], depth: int) -> dict[str, Value] | None:
        bits = self.integer() - 1
        if bits == -1:
            return None
        if bits < -1:
            raise SaveFormatError("Invalid HXS inline object mask.")
        fields = {}
        for name, prop in properties:
            if _is_nullable(prop):
                present = bits & 1
                bits >>= 1
                if not present:
                    continue
            fields[name] = self._value(prop, depth + 1)
        return fields
