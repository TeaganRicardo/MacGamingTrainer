"""Pure-Python HashLink 1.10 (v4/v5) bytecode reader, writer, and splice DOM.

Mirrors ``hl_code_read`` in upstream HashLink ``src/code.c`` (commit
``bcbaaddc7433341b1e4813e2c6b8d913db2a02b1``, tag 1.10) with zero third-party
dependencies.  Exposes the duck-typed DOM interface shared by
``build_live_boot.py`` and all Dead Cells bytecode splices, plus fast
unchanged-function stubbing for slim Direct in-process JIT overlays.
"""

from __future__ import annotations

import struct
from dataclasses import dataclass
from typing import Any

# hl_type_kind from HashLink 1.10 src/hl.h
HVOID = 0
HUI8 = 1
HUI16 = 2
HI32 = 3
HI64 = 4
HF32 = 5
HF64 = 6
HBOOL = 7
HBYTES = 8
HDYN = 9
HFUN = 10
HOBJ = 11
HARRAY = 12
HTYPE = 13
HREF = 14
HVIRTUAL = 15
HDYNOBJ = 16
HABSTRACT = 17
HENUM = 18
HNULL = 19
HMETHOD = 20
HSTRUCT = 21

TYPE_KIND_NAMES = (
    "HVOID", "HUI8", "HUI16", "HI32", "HI64", "HF32", "HF64", "HBOOL",
    "HBYTES", "HDYN", "HFUN", "HOBJ", "HARRAY", "HTYPE", "HREF", "HVIRTUAL",
    "HDYNOBJ", "HABSTRACT", "HENUM", "HNULL", "HMETHOD", "HSTRUCT",
)

# HashLink 1.10 src/opcodes.h, exact index order and Crashlink-compatible operand names.
# Operand kinds:
#   "reg"    -> Reg (VarInt)
#   "int"    -> VarInt (index / offset / field / global / fun / construct)
#   "bool"   -> BoolVal (VarInt 0 or 1)
#   "regs"   -> RegList (1-byte length + N VarInt Regs; follows p1, p2)
#   "switch" -> SwitchOffsets (VarInt length + N VarInt offsets; followed by "end")
OPCODE_SPECS: tuple[tuple[str, tuple[tuple[str, str], ...]], ...] = (
    ("Mov", (("dst", "reg"), ("src", "reg"))),
    ("Int", (("dst", "reg"), ("ptr", "int"))),
    ("Float", (("dst", "reg"), ("ptr", "int"))),
    ("Bool", (("dst", "reg"), ("value", "bool"))),
    ("Bytes", (("dst", "reg"), ("ptr", "int"))),
    ("String", (("dst", "reg"), ("ptr", "int"))),
    ("Null", (("dst", "reg"),)),
    ("Add", (("dst", "reg"), ("a", "reg"), ("b", "reg"))),
    ("Sub", (("dst", "reg"), ("a", "reg"), ("b", "reg"))),
    ("Mul", (("dst", "reg"), ("a", "reg"), ("b", "reg"))),
    ("SDiv", (("dst", "reg"), ("a", "reg"), ("b", "reg"))),
    ("UDiv", (("dst", "reg"), ("a", "reg"), ("b", "reg"))),
    ("SMod", (("dst", "reg"), ("a", "reg"), ("b", "reg"))),
    ("UMod", (("dst", "reg"), ("a", "reg"), ("b", "reg"))),
    ("Shl", (("dst", "reg"), ("a", "reg"), ("b", "reg"))),
    ("SShr", (("dst", "reg"), ("a", "reg"), ("b", "reg"))),
    ("UShr", (("dst", "reg"), ("a", "reg"), ("b", "reg"))),
    ("And", (("dst", "reg"), ("a", "reg"), ("b", "reg"))),
    ("Or", (("dst", "reg"), ("a", "reg"), ("b", "reg"))),
    ("Xor", (("dst", "reg"), ("a", "reg"), ("b", "reg"))),
    ("Neg", (("dst", "reg"), ("src", "reg"))),
    ("Not", (("dst", "reg"), ("src", "reg"))),
    ("Incr", (("dst", "reg"),)),
    ("Decr", (("dst", "reg"),)),
    ("Call0", (("dst", "reg"), ("fun", "int"))),
    ("Call1", (("dst", "reg"), ("fun", "int"), ("arg0", "reg"))),
    ("Call2", (("dst", "reg"), ("fun", "int"), ("arg0", "reg"), ("arg1", "reg"))),
    ("Call3", (("dst", "reg"), ("fun", "int"), ("arg0", "reg"), ("arg1", "reg"), ("arg2", "reg"))),
    ("Call4", (("dst", "reg"), ("fun", "int"), ("arg0", "reg"), ("arg1", "reg"), ("arg2", "reg"), ("arg3", "reg"))),
    ("CallN", (("dst", "reg"), ("fun", "int"), ("args", "regs"))),
    ("CallMethod", (("dst", "reg"), ("field", "int"), ("args", "regs"))),
    ("CallThis", (("dst", "reg"), ("field", "int"), ("args", "regs"))),
    ("CallClosure", (("dst", "reg"), ("fun", "reg"), ("args", "regs"))),
    ("StaticClosure", (("dst", "reg"), ("fun", "int"))),
    ("InstanceClosure", (("dst", "reg"), ("fun", "int"), ("obj", "reg"))),
    ("VirtualClosure", (("dst", "reg"), ("obj", "reg"), ("field", "int"))),
    ("GetGlobal", (("dst", "reg"), ("global", "int"))),
    ("SetGlobal", (("global", "int"), ("src", "reg"))),
    ("Field", (("dst", "reg"), ("obj", "reg"), ("field", "int"))),
    ("SetField", (("obj", "reg"), ("field", "int"), ("src", "reg"))),
    ("GetThis", (("dst", "reg"), ("field", "int"))),
    ("SetThis", (("field", "int"), ("src", "reg"))),
    ("DynGet", (("dst", "reg"), ("obj", "reg"), ("field", "int"))),
    ("DynSet", (("obj", "reg"), ("field", "int"), ("src", "reg"))),
    ("JTrue", (("cond", "reg"), ("offset", "int"))),
    ("JFalse", (("cond", "reg"), ("offset", "int"))),
    ("JNull", (("reg", "reg"), ("offset", "int"))),
    ("JNotNull", (("reg", "reg"), ("offset", "int"))),
    ("JSLt", (("a", "reg"), ("b", "reg"), ("offset", "int"))),
    ("JSGte", (("a", "reg"), ("b", "reg"), ("offset", "int"))),
    ("JSGt", (("a", "reg"), ("b", "reg"), ("offset", "int"))),
    ("JSLte", (("a", "reg"), ("b", "reg"), ("offset", "int"))),
    ("JULt", (("a", "reg"), ("b", "reg"), ("offset", "int"))),
    ("JUGte", (("a", "reg"), ("b", "reg"), ("offset", "int"))),
    ("JNotLt", (("a", "reg"), ("b", "reg"), ("offset", "int"))),
    ("JNotGte", (("a", "reg"), ("b", "reg"), ("offset", "int"))),
    ("JEq", (("a", "reg"), ("b", "reg"), ("offset", "int"))),
    ("JNotEq", (("a", "reg"), ("b", "reg"), ("offset", "int"))),
    ("JAlways", (("offset", "int"),)),
    ("ToDyn", (("dst", "reg"), ("src", "reg"))),
    ("ToSFloat", (("dst", "reg"), ("src", "reg"))),
    ("ToUFloat", (("dst", "reg"), ("src", "reg"))),
    ("ToInt", (("dst", "reg"), ("src", "reg"))),
    ("SafeCast", (("dst", "reg"), ("src", "reg"))),
    ("UnsafeCast", (("dst", "reg"), ("src", "reg"))),
    ("ToVirtual", (("dst", "reg"), ("src", "reg"))),
    ("Label", ()),
    ("Ret", (("ret", "reg"),)),
    ("Throw", (("exc", "reg"),)),
    ("Rethrow", (("exc", "reg"),)),
    ("Switch", (("reg", "reg"), ("offsets", "switch"), ("end", "int"))),
    ("NullCheck", (("reg", "reg"),)),
    ("Trap", (("exc", "reg"), ("offset", "int"))),
    ("EndTrap", (("exc", "reg"),)),
    ("GetI8", (("dst", "reg"), ("bytes", "reg"), ("index", "reg"))),
    ("GetI16", (("dst", "reg"), ("bytes", "reg"), ("index", "reg"))),
    ("GetMem", (("dst", "reg"), ("bytes", "reg"), ("index", "reg"))),
    ("GetArray", (("dst", "reg"), ("array", "reg"), ("index", "reg"))),
    ("SetI8", (("bytes", "reg"), ("index", "reg"), ("src", "reg"))),
    ("SetI16", (("bytes", "reg"), ("index", "reg"), ("src", "reg"))),
    ("SetMem", (("bytes", "reg"), ("index", "reg"), ("src", "reg"))),
    ("SetArray", (("array", "reg"), ("index", "reg"), ("src", "reg"))),
    ("New", (("dst", "reg"),)),
    ("ArraySize", (("dst", "reg"), ("array", "reg"))),
    ("Type", (("dst", "reg"), ("ty", "int"))),
    ("GetType", (("dst", "reg"), ("src", "reg"))),
    ("GetTID", (("dst", "reg"), ("src", "reg"))),
    ("Ref", (("dst", "reg"), ("src", "reg"))),
    ("Unref", (("dst", "reg"), ("src", "reg"))),
    ("Setref", (("dst", "reg"), ("value", "reg"))),
    ("MakeEnum", (("dst", "reg"), ("construct", "int"), ("args", "regs"))),
    ("EnumAlloc", (("dst", "reg"), ("construct", "int"))),
    ("EnumIndex", (("dst", "reg"), ("value", "reg"))),
    ("EnumField", (("dst", "reg"), ("value", "reg"), ("construct", "int"), ("field", "int"))),
    ("SetEnumField", (("value", "reg"), ("field", "int"), ("src", "reg"))),
    ("Assert", ()),
    ("RefData", (("dst", "reg"), ("src", "reg"))),
    ("RefOffset", (("dst", "reg"), ("reg", "reg"), ("offset", "reg"))),
    ("Nop", ()),
)

OP_BY_NAME: dict[str, int] = {name: idx for idx, (name, _) in enumerate(OPCODE_SPECS)}
opcodes: dict[str, dict[str, str]] = {name: dict(fields) for name, fields in OPCODE_SPECS}


class VarInt:
    __slots__ = ("value",)

    def __init__(self, value: int = 0) -> None:
        self.value = int(value)

    def __repr__(self) -> str:
        return f"{type(self).__name__}({self.value!r})"


class Reg(VarInt):
    __slots__ = ()


class tIndex(VarInt):
    __slots__ = ()

    def resolve(self, code: Bytecode) -> Type:
        return code.types[self.value]


class sIndex(VarInt):
    __slots__ = ()

    def resolve(self, code: Bytecode) -> str:
        return code.strings[self.value]


class BoolVal:
    __slots__ = ("value",)

    def __init__(self, value: bool = False) -> None:
        self.value = bool(value)


class RegList:
    __slots__ = ("value",)

    def __init__(self, value: list[Reg] | None = None) -> None:
        self.value = [v if isinstance(v, Reg) else Reg(v) for v in (value or ())]


class SwitchOffsets:
    __slots__ = ("value",)

    def __init__(self, value: list[VarInt] | None = None) -> None:
        self.value = [v if isinstance(v, VarInt) else VarInt(v) for v in (value or ())]


class Int32:
    __slots__ = ("value",)

    def __init__(self, value: int = 0) -> None:
        self.value = int(value)


class Float64:
    __slots__ = ("raw", "value")

    def __init__(self, raw: bytes) -> None:
        self.raw = raw
        self.value = struct.unpack("<d", raw)[0]


class DebugInfo:
    """Lazy-decoded per-op debug info that preserves raw bytes when unmutated."""

    __slots__ = ("_raw", "_nops", "_decoded")

    def __init__(self, raw: bytes, nops: int) -> None:
        self._raw = raw
        self._nops = nops
        self._decoded: list[tuple[int, int]] | None = None

    @property
    def value(self) -> list[tuple[int, int]]:
        if self._decoded is None:
            self._decoded = decode_debug_bytes(self._raw, self._nops)
            self._raw = b""
        return self._decoded

    @value.setter
    def value(self, items: list[tuple[int, int]]) -> None:
        self._decoded = list(items)
        self._raw = b""

    def serialise(self) -> bytes:
        if self._decoded is None:
            return self._raw
        return encode_debug_pairs(self._decoded)


class Opcode:
    TYPE_MAP: dict[str, type] = {
        "reg": Reg,
        "int": VarInt,
        "bool": BoolVal,
        "regs": RegList,
        "switch": SwitchOffsets,
    }

    __slots__ = ("op", "df")

    def __init__(self, op: str, df: dict[str, Any]) -> None:
        self.op = op
        self.df = df

    def __repr__(self) -> str:
        return f"Opcode({self.op!r}, {self.df!r})"


@dataclass
class FieldDef:
    name: sIndex
    type: tIndex


@dataclass
class ProtoDef:
    name: sIndex
    findex: VarInt
    pindex: VarInt


@dataclass
class Fun:
    args: list[tIndex]
    ret: tIndex


@dataclass
class Obj:
    name: sIndex
    super: tIndex
    global_value: VarInt
    fields: list[FieldDef]
    proto: list[ProtoDef]
    bindings: list[tuple[VarInt, VarInt]]

    def resolve_fields(self, code: Bytecode) -> list[FieldDef]:
        chain: list[Obj] = []
        current: Obj = self
        while True:
            chain.append(current)
            if current.super.value < 0:
                break
            parent_def = code.types[current.super.value].definition
            assert isinstance(parent_def, Obj)
            current = parent_def
        out: list[FieldDef] = []
        for obj in reversed(chain):
            out.extend(obj.fields)
        return out


@dataclass
class Virtual:
    fields: list[FieldDef]


@dataclass
class EnumConstruct:
    name: sIndex
    params: list[tIndex]


@dataclass
class EnumDef:
    name: sIndex
    global_value: VarInt
    constructs: list[EnumConstruct]


@dataclass
class AbstractDef:
    name: sIndex


@dataclass
class ParamTypeDef:
    tparam: tIndex


@dataclass
class Type:
    kind: int
    definition: Any


@dataclass
class NativeDef:
    lib: sIndex
    name: sIndex
    type: tIndex
    findex: VarInt


class Function:
    """HashLink function record; preserves raw body bytes when untouched."""

    __slots__ = (
        "type", "findex", "nregs", "nops", "regs", "ops",
        "debuginfo", "assigns", "_raw_body", "_stubbed",
    )

    def __init__(
        self,
        type_index: tIndex,
        findex: VarInt,
        regs: list[tIndex],
        ops: list[Opcode],
        debuginfo: DebugInfo,
        assigns: list[tuple[VarInt, VarInt]],
        raw_body: bytes | None = None,
    ) -> None:
        self.type = type_index
        self.findex = findex
        self.regs = regs
        self.ops = ops
        self.nregs = VarInt(len(regs))
        self.nops = VarInt(len(ops))
        self.debuginfo = debuginfo
        self.assigns = assigns
        self._raw_body = raw_body
        self._stubbed = False

    def resolve_fun(self, code: Bytecode) -> Fun:
        definition = code.types[self.type.value].definition
        assert isinstance(definition, Fun)
        return definition


class _Reader:
    __slots__ = ("data", "pos", "length")

    def __init__(self, data: bytes) -> None:
        self.data = data
        self.pos = 0
        self.length = len(data)

    def byte(self) -> int:
        b = self.data[self.pos]
        self.pos += 1
        return b

    def raw(self, size: int) -> bytes:
        start = self.pos
        self.pos = start + size
        return self.data[start:self.pos]

    def i32(self) -> int:
        val, = struct.unpack_from("<i", self.data, self.pos)
        self.pos += 4
        return val

    def index(self) -> int:
        data = self.data
        pos = self.pos
        b = data[pos]
        if not (b & 0x80):
            self.pos = pos + 1
            return b & 0x7F
        if not (b & 0x40):
            v = data[pos + 1] | ((b & 31) << 8)
            self.pos = pos + 2
            return -v if (b & 0x20) else v
        v = ((b & 31) << 24) | (data[pos + 1] << 16) | (data[pos + 2] << 8) | data[pos + 3]
        self.pos = pos + 4
        return -v if (b & 0x20) else v


def write_index(out: bytearray, v: int) -> None:
    if 0 <= v < 0x80:
        out.append(v)
        return
    neg = v < 0
    a = -v if neg else v
    if a < 0x2000:
        out.append(0x80 | (0x20 if neg else 0) | (a >> 8))
        out.append(a & 0xFF)
    elif a < 0x20000000:
        out.append(0xC0 | (0x20 if neg else 0) | (a >> 24))
        out.append((a >> 16) & 0xFF)
        out.append((a >> 8) & 0xFF)
        out.append(a & 0xFF)
    else:
        raise ValueError(f"HashLink index out of range: {v}")


def _read_strings(r: _Reader, count: int) -> list[bytes]:
    size = r.i32()
    blob = r.raw(size)
    out: list[bytes] = []
    pos = 0
    for _ in range(count):
        slen = r.index()
        out.append(blob[pos:pos + slen])
        pos += slen + 1
    return out


def _write_strings(out: bytearray, strings: list[bytes]) -> None:
    blob = b"".join(item + b"\0" for item in strings)
    out += struct.pack("<i", len(blob))
    out += blob
    for item in strings:
        write_index(out, len(item))


def decode_debug_bytes(raw: bytes, nops: int) -> list[tuple[int, int]]:
    pairs: list[tuple[int, int]] = []
    curfile = -1
    curline = 0
    pos = 0
    while len(pairs) < nops:
        c = raw[pos]
        pos += 1
        if c & 1:
            curfile = ((c >> 1) << 8) | raw[pos]
            pos += 1
        elif c & 2:
            delta = c >> 6
            count = (c >> 2) & 15
            for _ in range(count):
                pairs.append((curfile, curline))
            curline += delta
        elif c & 4:
            curline += c >> 3
            pairs.append((curfile, curline))
        else:
            b2 = raw[pos]
            b3 = raw[pos + 1]
            pos += 2
            curline = (c >> 3) | (b2 << 5) | (b3 << 13)
            pairs.append((curfile, curline))
    return pairs


def encode_debug_pairs(pairs: list[tuple[int, int]]) -> bytes:
    if not pairs:
        return b""
    out = bytearray()
    curfile = -1
    curline = 0
    index = 0
    total = len(pairs)
    while index < total:
        file_idx, line = pairs[index]
        if file_idx != curfile:
            out.append(((file_idx >> 8) << 1) | 1)
            out.append(file_idx & 0xFF)
            curfile = file_idx
        if line == curline:
            run = 1
            while run < 15 and index + run < total and pairs[index + run] == (curfile, curline):
                run += 1
            if run >= 2:
                out.append((run << 2) | 2)
                index += run
                continue
        delta = line - curline
        if 0 <= delta < 32:
            out.append((delta << 3) | 4)
        else:
            out.append((line & 0x1F) << 3)
            out.append((line >> 5) & 0xFF)
            out.append((line >> 13) & 0xFF)
        curline = line
        index += 1
    return bytes(out)


def _skip_debug_bytes(r: _Reader, nops: int) -> bytes:
    start = r.pos
    data = r.data
    pos = start
    i = 0
    while i < nops:
        c = data[pos]
        pos += 1
        if c & 1:
            pos += 1
        elif c & 2:
            i += (c >> 2) & 15
        elif c & 4:
            i += 1
        else:
            pos += 2
            i += 1
    r.pos = pos
    return data[start:pos]


def _read_opcode(r: _Reader) -> Opcode:
    code = r.byte()
    name, fields = OPCODE_SPECS[code]
    df: dict[str, Any] = {}
    for fname, kind in fields:
        if kind == "reg":
            df[fname] = Reg(r.index())
        elif kind == "int":
            df[fname] = VarInt(r.index())
        elif kind == "bool":
            df[fname] = BoolVal(bool(r.index()))
        elif kind == "regs":
            n = r.byte()
            df[fname] = RegList([Reg(r.index()) for _ in range(n)])
        elif kind == "switch":
            n = r.index()
            df[fname] = SwitchOffsets([VarInt(r.index()) for _ in range(n)])
        else:
            raise ValueError(f"Unknown operand kind: {kind}")
    return Opcode(name, df)


def _write_opcode(out: bytearray, op: Opcode) -> None:
    code = OP_BY_NAME[op.op]
    _, fields = OPCODE_SPECS[code]
    out.append(code)
    for fname, kind in fields:
        val = op.df[fname]
        if kind in ("reg", "int"):
            write_index(out, val.value)
        elif kind == "bool":
            write_index(out, 1 if val.value else 0)
        elif kind == "regs":
            items = val.value
            out.append(len(items))
            for reg in items:
                write_index(out, reg.value)
        elif kind == "switch":
            items = val.value
            write_index(out, len(items))
            for off in items:
                write_index(out, off.value)
        else:
            raise ValueError(f"Unknown operand kind: {kind}")


class Bytecode:
    """HashLink 1.10 bytecode module."""

    def __init__(self) -> None:
        self.version: VarInt = VarInt(4)
        self.flags: VarInt = VarInt(1)
        self.entrypoint: VarInt = VarInt(0)
        self.ints: list[Int32] = []
        self.floats: list[Float64] = []
        self._strings_bytes: list[bytes] = []
        self.strings: list[str] = []
        self.bytes_blob: bytes = b""
        self.bytes_pos: list[int] = []
        self.debugfiles: list[bytes] = []
        self.types: list[Type] = []
        self.global_types: list[tIndex] = []
        self.natives: list[NativeDef] = []
        self.functions: list[Function] = []
        self.constants: list[tuple[int, list[int]]] = []
        self.section_offsets: dict[str, int] = {}
        self._fn_by_findex: dict[int, Function] = {}
        self._fn_index_by_findex: dict[int, int] = {}
        self._func_names: dict[int, str] | None = None
        self._int_index: dict[int, int] = {}
        self._string_index: dict[str, int] = {}

    @classmethod
    def from_bytes(cls, data: bytes) -> Bytecode:
        code = cls()
        r = _Reader(data)
        if r.raw(3) != b"HLB":
            raise ValueError("Not a HashLink bytecode stream (missing HLB header).")
        code.version = VarInt(r.byte())
        code.flags = VarInt(r.index())
        offsets = code.section_offsets
        offsets["nints"] = r.pos
        nints = r.index()
        offsets["nfloats"] = r.pos
        nfloats = r.index()
        offsets["nstrings"] = r.pos
        nstrings = r.index()
        nbytes = r.index() if code.version.value >= 5 else 0
        offsets["ntypes"] = r.pos
        ntypes = r.index()
        offsets["nglobals"] = r.pos
        nglobals = r.index()
        offsets["nnatives"] = r.pos
        nnatives = r.index()
        offsets["nfunctions"] = r.pos
        nfunctions = r.index()
        offsets["nconstants"] = r.pos
        nconstants = r.index() if code.version.value >= 4 else 0
        offsets["entrypoint"] = r.pos
        code.entrypoint = VarInt(r.index())

        offsets["ints"] = r.pos
        ints_raw = struct.unpack_from(f"<{nints}i", data, r.pos)
        r.pos += 4 * nints
        code.ints = [Int32(v) for v in ints_raw]
        code._int_index = {v: i for i, v in enumerate(ints_raw)}

        offsets["floats"] = r.pos
        code.floats = [Float64(r.raw(8)) for _ in range(nfloats)]

        offsets["strings"] = r.pos
        code._strings_bytes = _read_strings(r, nstrings)
        code.strings = [b.decode("utf-8", errors="surrogateescape") for b in code._strings_bytes]
        code._string_index = {s: i for i, s in enumerate(code.strings)}

        if code.version.value >= 5:
            offsets["bytes"] = r.pos
            bsize = r.i32()
            code.bytes_blob = r.raw(bsize)
            code.bytes_pos = [r.index() for _ in range(nbytes)]

        if code.flags.value & 1:
            offsets["debugfiles"] = r.pos
            ndebug = r.index()
            code.debugfiles = _read_strings(r, ndebug)

        offsets["types"] = r.pos
        for i in range(ntypes):
            offsets[f"type {i}"] = r.pos
            code.types.append(_read_type(r))
        offsets[f"type {ntypes}"] = r.pos

        offsets["globals"] = r.pos
        code.global_types = [tIndex(r.index()) for _ in range(nglobals)]

        offsets["natives"] = r.pos
        for _ in range(nnatives):
            code.natives.append(NativeDef(
                lib=sIndex(r.index()),
                name=sIndex(r.index()),
                type=tIndex(r.index()),
                findex=VarInt(r.index()),
            ))

        offsets["functions"] = r.pos
        has_debug = bool(code.flags.value & 1)
        has_assigns = has_debug and code.version.value >= 3
        for i in range(nfunctions):
            offsets[f"function {i}"] = r.pos
            fn_type = tIndex(r.index())
            findex = VarInt(r.index())
            nregs = r.index()
            nops = r.index()
            regs = [tIndex(r.index()) for _ in range(nregs)]
            ops = [_read_opcode(r) for _ in range(nops)]
            if has_debug:
                debug_raw = _skip_debug_bytes(r, nops)
                assigns = [(VarInt(r.index()), VarInt(r.index())) for _ in range(r.index())] if has_assigns else []
            else:
                debug_raw = b""
                assigns = []
            fn = Function(fn_type, findex, regs, ops, DebugInfo(debug_raw, nops), assigns)
            code.functions.append(fn)
            code._fn_by_findex[findex.value] = fn
            code._fn_index_by_findex[findex.value] = i
        offsets[f"function {nfunctions}"] = r.pos

        offsets["constants"] = r.pos
        for _ in range(nconstants):
            g = r.index()
            nf = r.index()
            fields = [r.index() for _ in range(nf)]
            code.constants.append((g, fields))
        offsets["end"] = r.pos
        if r.pos != len(data):
            raise ValueError(f"Trailing bytes in HashLink bytecode: {len(data) - r.pos}")
        return code

    def fn(self, findex: int) -> Function:
        return self._fn_by_findex[findex]

    def fn_index(self, findex: int) -> int:
        return self._fn_index_by_findex[findex]

    def add_i32(self, value: int) -> VarInt:
        existing = self._int_index.get(value)
        if existing is not None:
            return VarInt(existing)
        idx = len(self.ints)
        self.ints.append(Int32(value))
        self._int_index[value] = idx
        return VarInt(idx)

    def add_string(self, value: str) -> sIndex:
        existing = self._string_index.get(value)
        if existing is not None:
            return sIndex(existing)
        idx = len(self.strings)
        self.strings.append(value)
        self._strings_bytes.append(value.encode("utf-8"))
        self._string_index[value] = idx
        return sIndex(idx)

    def full_func_name(self, function: Function) -> str:
        if self._func_names is None:
            names: dict[int, str] = {}
            for item in self.types:
                if isinstance(item.definition, Obj):
                    obj = item.definition
                    tname = obj.name.resolve(self)
                    for proto in obj.proto:
                        names[proto.findex.value] = f"{tname}.{proto.name.resolve(self)}"
                    if obj.bindings:
                        fields = obj.resolve_fields(self)
                        for fidx, findex in obj.bindings:
                            if 0 <= fidx.value < len(fields):
                                names[findex.value] = f"{tname}.{fields[fidx.value].name.resolve(self)}"
            self._func_names = names
        return self._func_names.get(function.findex.value, f"fun${function.findex.value}")

    def stub_unchanged_functions(self, keep_findexes: set[int]) -> int:
        """Replace unchanged function bodies with empty (0-reg, 0-op) stubs.

        Preserves ``nfunctions``, function order, ``findex``, and ``type`` for
        every function so ``hl_code_read`` and ``hl_module_alloc`` keep exact
        table parity while shrinking the payload and parse time.
        """
        stubbed = 0
        for fn in self.functions:
            if fn.findex.value in keep_findexes:
                continue
            fn.regs = []
            fn.ops = []
            fn.nregs = VarInt(0)
            fn.nops = VarInt(0)
            fn.debuginfo = DebugInfo(b"", 0)
            fn.assigns = []
            fn._stubbed = True
            stubbed += 1
        return stubbed

    def serialise(self) -> bytes:
        out = bytearray(b"HLB")
        out.append(self.version.value)
        write_index(out, self.flags.value)
        offsets: dict[str, int] = {}
        offsets["nints"] = len(out)
        write_index(out, len(self.ints))
        offsets["nfloats"] = len(out)
        write_index(out, len(self.floats))
        offsets["nstrings"] = len(out)
        write_index(out, len(self._strings_bytes))
        if self.version.value >= 5:
            write_index(out, len(self.bytes_pos))
        offsets["ntypes"] = len(out)
        write_index(out, len(self.types))
        offsets["nglobals"] = len(out)
        write_index(out, len(self.global_types))
        offsets["nnatives"] = len(out)
        write_index(out, len(self.natives))
        offsets["nfunctions"] = len(out)
        write_index(out, len(self.functions))
        offsets["nconstants"] = len(out)
        if self.version.value >= 4:
            write_index(out, len(self.constants))
        offsets["entrypoint"] = len(out)
        write_index(out, self.entrypoint.value)

        offsets["ints"] = len(out)
        if self.ints:
            out += struct.pack(f"<{len(self.ints)}i", *(item.value for item in self.ints))

        offsets["floats"] = len(out)
        for fval in self.floats:
            out += fval.raw

        offsets["strings"] = len(out)
        _write_strings(out, self._strings_bytes)

        if self.version.value >= 5:
            offsets["bytes"] = len(out)
            out += struct.pack("<i", len(self.bytes_blob))
            out += self.bytes_blob
            for pos in self.bytes_pos:
                write_index(out, pos)

        has_debug = bool(self.flags.value & 1)
        if has_debug:
            offsets["debugfiles"] = len(out)
            write_index(out, len(self.debugfiles))
            _write_strings(out, self.debugfiles)

        offsets["types"] = len(out)
        for i, item in enumerate(self.types):
            offsets[f"type {i}"] = len(out)
            _write_type(out, item)
        offsets[f"type {len(self.types)}"] = len(out)

        offsets["globals"] = len(out)
        for g in self.global_types:
            write_index(out, g.value)

        offsets["natives"] = len(out)
        for native in self.natives:
            write_index(out, native.lib.value)
            write_index(out, native.name.value)
            write_index(out, native.type.value)
            write_index(out, native.findex.value)

        offsets["functions"] = len(out)
        has_assigns = has_debug and self.version.value >= 3
        for i, fn in enumerate(self.functions):
            offsets[f"function {i}"] = len(out)
            write_index(out, fn.type.value)
            write_index(out, fn.findex.value)
            write_index(out, len(fn.regs))
            write_index(out, len(fn.ops))
            for reg in fn.regs:
                write_index(out, reg.value)
            for op in fn.ops:
                _write_opcode(out, op)
            if has_debug:
                out += fn.debuginfo.serialise()
                if has_assigns:
                    write_index(out, len(fn.assigns))
                    for name_idx, pos_idx in fn.assigns:
                        write_index(out, name_idx.value)
                        write_index(out, pos_idx.value)
        offsets[f"function {len(self.functions)}"] = len(out)

        offsets["constants"] = len(out)
        for g, fields in self.constants:
            write_index(out, g)
            write_index(out, len(fields))
            for field_val in fields:
                write_index(out, field_val)
        offsets["end"] = len(out)
        self.section_offsets = offsets
        return bytes(out)


def _read_type(r: _Reader) -> Type:
    kind = r.byte()
    if kind in (HFUN, HMETHOD):
        nargs = r.byte()
        args = [tIndex(r.index()) for _ in range(nargs)]
        ret = tIndex(r.index())
        return Type(kind, Fun(args=args, ret=ret))
    if kind in (HOBJ, HSTRUCT):
        name = sIndex(r.index())
        super_type = tIndex(r.index())
        global_value = VarInt(r.index())
        nfields = r.index()
        nproto = r.index()
        nbindings = r.index()
        fields = [FieldDef(sIndex(r.index()), tIndex(r.index())) for _ in range(nfields)]
        proto = [ProtoDef(sIndex(r.index()), VarInt(r.index()), VarInt(r.index())) for _ in range(nproto)]
        bindings = [(VarInt(r.index()), VarInt(r.index())) for _ in range(nbindings)]
        return Type(kind, Obj(name, super_type, global_value, fields, proto, bindings))
    if kind in (HREF, HNULL):
        return Type(kind, ParamTypeDef(tIndex(r.index())))
    if kind == HVIRTUAL:
        nfields = r.index()
        fields = [FieldDef(sIndex(r.index()), tIndex(r.index())) for _ in range(nfields)]
        return Type(kind, Virtual(fields))
    if kind == HABSTRACT:
        return Type(kind, AbstractDef(sIndex(r.index())))
    if kind == HENUM:
        name = sIndex(r.index())
        global_value = VarInt(r.index())
        nconstructs = r.index()
        constructs = []
        for _ in range(nconstructs):
            cname = sIndex(r.index())
            nparams = r.index()
            params = [tIndex(r.index()) for _ in range(nparams)]
            constructs.append(EnumConstruct(cname, params))
        return Type(kind, EnumDef(name, global_value, constructs))
    return Type(kind, None)


def _write_type(out: bytearray, item: Type) -> None:
    kind = item.kind
    out.append(kind)
    if kind in (HFUN, HMETHOD):
        fun: Fun = item.definition
        out.append(len(fun.args))
        for arg in fun.args:
            write_index(out, arg.value)
        write_index(out, fun.ret.value)
    elif kind in (HOBJ, HSTRUCT):
        obj: Obj = item.definition
        write_index(out, obj.name.value)
        write_index(out, obj.super.value)
        write_index(out, obj.global_value.value)
        write_index(out, len(obj.fields))
        write_index(out, len(obj.proto))
        write_index(out, len(obj.bindings))
        for field in obj.fields:
            write_index(out, field.name.value)
            write_index(out, field.type.value)
        for proto in obj.proto:
            write_index(out, proto.name.value)
            write_index(out, proto.findex.value)
            write_index(out, proto.pindex.value)
        for fidx, findex in obj.bindings:
            write_index(out, fidx.value)
            write_index(out, findex.value)
    elif kind in (HREF, HNULL):
        write_index(out, item.definition.tparam.value)
    elif kind == HVIRTUAL:
        virt: Virtual = item.definition
        write_index(out, len(virt.fields))
        for field in virt.fields:
            write_index(out, field.name.value)
            write_index(out, field.type.value)
    elif kind == HABSTRACT:
        write_index(out, item.definition.name.value)
    elif kind == HENUM:
        enum_def: EnumDef = item.definition
        write_index(out, enum_def.name.value)
        write_index(out, enum_def.global_value.value)
        write_index(out, len(enum_def.constructs))
        for construct in enum_def.constructs:
            write_index(out, construct.name.value)
            write_index(out, len(construct.params))
            for param in construct.params:
                write_index(out, param.value)
