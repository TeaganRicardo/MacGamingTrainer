"""Minimal HashLink bytecode (v4/v5) reader and writer for the hot-reload spike.

Mirrors hl_code_read in HashLink src/code.c (commit bcbaadd, tag 1.10). The
spike only needs to append ints/globals and replace one function body, so the
model keeps every section as plain Python values and re-serialises them; a
round trip must reproduce the input byte for byte.
"""

from __future__ import annotations

import struct

# OP(name, nargs) from src/opcodes.h at 1.10, in order.
OPCODES = [
    ("Mov", 2), ("Int", 2), ("Float", 2), ("Bool", 2), ("Bytes", 2), ("String", 2), ("Null", 1),
    ("Add", 3), ("Sub", 3), ("Mul", 3), ("SDiv", 3), ("UDiv", 3), ("SMod", 3), ("UMod", 3),
    ("Shl", 3), ("SShr", 3), ("UShr", 3), ("And", 3), ("Or", 3), ("Xor", 3),
    ("Neg", 2), ("Not", 2), ("Incr", 1), ("Decr", 1),
    ("Call0", 2), ("Call1", 3), ("Call2", 4), ("Call3", 5), ("Call4", 6),
    ("CallN", -1), ("CallMethod", -1), ("CallThis", -1), ("CallClosure", -1),
    ("StaticClosure", 2), ("InstanceClosure", 3), ("VirtualClosure", 3),
    ("GetGlobal", 2), ("SetGlobal", 2), ("Field", 3), ("SetField", 3), ("GetThis", 2), ("SetThis", 2),
    ("DynGet", 3), ("DynSet", 3),
    ("JTrue", 2), ("JFalse", 2), ("JNull", 2), ("JNotNull", 2), ("JSLt", 3), ("JSGte", 3), ("JSGt", 3),
    ("JSLte", 3), ("JULt", 3), ("JUGte", 3), ("JNotLt", 3), ("JNotGte", 3), ("JEq", 3), ("JNotEq", 3),
    ("JAlways", 1),
    ("ToDyn", 2), ("ToSFloat", 2), ("ToUFloat", 2), ("ToInt", 2), ("SafeCast", 2), ("UnsafeCast", 2),
    ("ToVirtual", 2),
    ("Label", 0), ("Ret", 1), ("Throw", 1), ("Rethrow", 1), ("Switch", -1), ("NullCheck", 1),
    ("Trap", 2), ("EndTrap", 1),
    ("GetI8", 3), ("GetI16", 3), ("GetMem", 3), ("GetArray", 3), ("SetI8", 3), ("SetI16", 3),
    ("SetMem", 3), ("SetArray", 3),
    ("New", 1), ("ArraySize", 2), ("Type", 2), ("GetType", 2), ("GetTID", 2),
    ("Ref", 2), ("Unref", 2), ("Setref", 2),
    ("MakeEnum", -1), ("EnumAlloc", 2), ("EnumIndex", 2), ("EnumField", 4), ("SetEnumField", 3),
    ("Assert", 0), ("RefData", 2), ("RefOffset", 3), ("Nop", 0),
]
OP = {name: index for index, (name, _) in enumerate(OPCODES)}
VARIADIC = {OP[name] for name in ("CallN", "CallClosure", "CallMethod", "CallThis", "MakeEnum")}

HFUN, HOBJ, HREF, HVIRTUAL, HABSTRACT, HENUM, HNULL, HMETHOD, HSTRUCT = 10, 11, 14, 15, 17, 18, 19, 20, 21  # hl.h hl_type_kind
HI32 = 3


class Reader:
    def __init__(self, data: bytes) -> None:
        self.data, self.pos = data, 0

    def byte(self) -> int:
        self.pos += 1
        return self.data[self.pos - 1]

    def raw(self, size: int) -> bytes:
        self.pos += size
        return self.data[self.pos - size:self.pos]

    def i32(self) -> int:
        return struct.unpack("<i", self.raw(4))[0]

    def index(self) -> int:
        b = self.byte()
        if not b & 0x80:
            return b & 0x7F
        if not b & 0x40:
            v = self.byte() | ((b & 31) << 8)
            return -v if b & 0x20 else v
        c, d, e = self.byte(), self.byte(), self.byte()
        v = ((b & 31) << 24) | (c << 16) | (d << 8) | e
        return -v if b & 0x20 else v


def write_index(out: bytearray, v: int) -> None:
    neg, a = v < 0, abs(v)
    if not neg and a < 0x80:
        out.append(a)
    elif a < 0x2000:
        out += bytes([0x80 | (0x20 if neg else 0) | (a >> 8), a & 0xFF])
    elif a < 0x20000000:
        out += bytes([0xC0 | (0x20 if neg else 0) | (a >> 24), (a >> 16) & 0xFF, (a >> 8) & 0xFF, a & 0xFF])
    else:
        raise ValueError("index too large")


def read_strings(r: Reader, count: int) -> list[bytes]:
    blob = r.raw(r.i32())
    out, pos = [], 0
    for _ in range(count):
        size = r.index()
        out.append(blob[pos:pos + size])
        pos += size + 1
    return out


def write_strings(out: bytearray, strings: list[bytes]) -> None:
    blob = b"".join(s + b"\0" for s in strings)
    out += struct.pack("<i", len(blob)) + blob
    for s in strings:
        write_index(out, len(s))


class Code:
    """Parsed bytecode; types/functions keep a token list so they round-trip."""

    @classmethod
    def parse(cls, data: bytes) -> "Code":
        self, r = cls(), Reader(data)
        if r.raw(3) != b"HLB":
            raise ValueError("not HashLink bytecode")
        self.version = r.byte()
        self.flags = r.index()
        counts = ["nints", "nfloats", "nstrings"] + (["nbytes"] if self.version >= 5 else []) + [
            "ntypes", "nglobals", "nnatives", "nfunctions"] + (["nconstants"] if self.version >= 4 else []) + ["entrypoint"]
        n = {name: r.index() for name in counts}
        self.entrypoint = n["entrypoint"]
        self.ints = [r.i32() for _ in range(n["nints"])]
        self.floats = [r.raw(8) for _ in range(n["nfloats"])]
        self.strings = read_strings(r, n["nstrings"])
        self.bytes_blob, self.bytes_pos = b"", []
        if self.version >= 5:
            self.bytes_blob = r.raw(r.i32())
            self.bytes_pos = [r.index() for _ in range(n["nbytes"])]
        self.debugfiles = []
        if self.flags & 1:
            self.debugfiles = read_strings(r, r.index())
        self.types = [self._read_type(r) for _ in range(n["ntypes"])]
        self.globals = [r.index() for _ in range(n["nglobals"])]
        self.natives = [(r.index(), r.index(), r.index(), r.index()) for _ in range(n["nnatives"])]
        self.functions = [self._read_function(r) for _ in range(n["nfunctions"])]
        self.constants = []
        for _ in range(n.get("nconstants", 0)):
            g, nf = r.index(), r.index()
            self.constants.append((g, [r.index() for _ in range(nf)]))
        if r.pos != len(data):
            raise ValueError("trailing data")
        return self

    @staticmethod
    def _read_type(r: Reader) -> dict:
        kind = r.byte()
        t = {"kind": kind}
        if kind in (HFUN, HMETHOD):
            nargs = r.byte()
            t["args"] = [r.index() for _ in range(nargs)]
            t["ret"] = r.index()
        elif kind in (HOBJ, HSTRUCT):
            t["name"], t["super"], t["global"] = r.index(), r.index(), r.index()
            nfields, nproto, nbind = r.index(), r.index(), r.index()
            t["fields"] = [(r.index(), r.index()) for _ in range(nfields)]
            t["proto"] = [(r.index(), r.index(), r.index()) for _ in range(nproto)]
            t["bindings"] = [(r.index(), r.index()) for _ in range(nbind)]
        elif kind in (HREF, HNULL):
            t["param"] = r.index()
        elif kind == HVIRTUAL:
            t["fields"] = [(r.index(), r.index()) for _ in range(r.index())]
        elif kind == HABSTRACT:
            t["name"] = r.index()
        elif kind == HENUM:
            t["name"], t["global"] = r.index(), r.index()
            t["constructs"] = []
            for _ in range(r.byte()):
                name = r.index()
                t["constructs"].append((name, [r.index() for _ in range(r.index())]))
        return t

    @staticmethod
    def _write_type(out: bytearray, t: dict) -> None:
        kind = t["kind"]
        out.append(kind)
        if kind in (HFUN, HMETHOD):
            out.append(len(t["args"]))
            for a in t["args"]:
                write_index(out, a)
            write_index(out, t["ret"])
        elif kind in (HOBJ, HSTRUCT):
            for v in (t["name"], t["super"], t["global"], len(t["fields"]), len(t["proto"]), len(t["bindings"])):
                write_index(out, v)
            for item in t["fields"] + t["proto"] + t["bindings"]:
                for v in item:
                    write_index(out, v)
        elif kind in (HREF, HNULL):
            write_index(out, t["param"])
        elif kind == HVIRTUAL:
            write_index(out, len(t["fields"]))
            for item in t["fields"]:
                for v in item:
                    write_index(out, v)
        elif kind == HABSTRACT:
            write_index(out, t["name"])
        elif kind == HENUM:
            write_index(out, t["name"])
            write_index(out, t["global"])
            out.append(len(t["constructs"]))
            for name, params in t["constructs"]:
                write_index(out, name)
                write_index(out, len(params))
                for p in params:
                    write_index(out, p)

    def _read_function(self, r: Reader) -> dict:
        f = {"type": r.index(), "findex": r.index()}
        nregs, nops = r.index(), r.index()
        f["regs"] = [r.index() for _ in range(nregs)]
        f["ops"] = [self._read_op(r) for _ in range(nops)]
        if self.flags & 1:
            start = r.pos
            i = 0
            while i < nops:  # skip debug infos (hl_read_debug_infos), keep raw
                c = r.byte()
                if c & 1:
                    r.byte()
                elif c & 2:
                    i += (c >> 2) & 15
                elif c & 4:
                    i += 1
                else:
                    r.byte(), r.byte()
                    i += 1
            f["debug"] = r.data[start:r.pos]
            f["assigns"] = []
            if self.version >= 3:
                f["assigns"] = [(r.index(), r.index()) for _ in range(r.index())]
        return f

    @staticmethod
    def _read_op(r: Reader) -> tuple:
        op = r.byte()
        nargs = OPCODES[op][1]
        if nargs >= 0 and nargs <= 4:
            return (op, *[r.index() for _ in range(nargs)])
        if op in VARIADIC:
            p1, p2, n = r.index(), r.index(), r.byte()
            return (op, p1, p2, [r.index() for _ in range(n)])
        if op == OP["Switch"]:
            p1, n = r.index(), r.index()
            return (op, p1, [r.index() for _ in range(n)], r.index())
        return (op, *[r.index() for _ in range(nargs)])

    @staticmethod
    def _write_op(out: bytearray, op: tuple) -> None:
        out.append(op[0])
        if op[0] in VARIADIC:
            write_index(out, op[1])
            write_index(out, op[2])
            out.append(len(op[3]))
            for v in op[3]:
                write_index(out, v)
        elif op[0] == OP["Switch"]:
            write_index(out, op[1])
            write_index(out, len(op[2]))
            for v in op[2]:
                write_index(out, v)
            write_index(out, op[3])
        else:
            for v in op[1:]:
                write_index(out, v)

    def serialise(self) -> bytes:
        out = bytearray(b"HLB")
        out.append(self.version)
        write_index(out, self.flags)
        counts = [len(self.ints), len(self.floats), len(self.strings)]
        if self.version >= 5:
            counts.append(len(self.bytes_pos))
        counts += [len(self.types), len(self.globals), len(self.natives), len(self.functions)]
        if self.version >= 4:
            counts.append(len(self.constants))
        for v in counts + [self.entrypoint]:
            write_index(out, v)
        for v in self.ints:
            out += struct.pack("<i", v)
        for v in self.floats:
            out += v
        write_strings(out, self.strings)
        if self.version >= 5:
            out += struct.pack("<i", len(self.bytes_blob)) + self.bytes_blob
            for v in self.bytes_pos:
                write_index(out, v)
        if self.flags & 1:
            write_index(out, len(self.debugfiles))
            write_strings(out, self.debugfiles)
        for t in self.types:
            self._write_type(out, t)
        for g in self.globals:
            write_index(out, g)
        for native in self.natives:
            for v in native:
                write_index(out, v)
        for f in self.functions:
            for v in (f["type"], f["findex"], len(f["regs"]), len(f["ops"])):
                write_index(out, v)
            for v in f["regs"]:
                write_index(out, v)
            for op in f["ops"]:
                self._write_op(out, op)
            if self.flags & 1:
                out += f["debug"]
                if self.version >= 3:
                    write_index(out, len(f["assigns"]))
                    for a, b in f["assigns"]:
                        write_index(out, a)
                        write_index(out, b)
        for g, fields in self.constants:
            write_index(out, g)
            write_index(out, len(fields))
            for v in fields:
                write_index(out, v)
        return bytes(out)

    # -- lookups -------------------------------------------------------------
    def string(self, index: int) -> str:
        return self.strings[index].decode()

    def obj_type(self, name: str) -> int:
        for i, t in enumerate(self.types):
            if t["kind"] in (HOBJ, HSTRUCT) and self.string(t["name"]) == name:
                return i
        raise KeyError(name)

    def field_index(self, type_index: int, name: str) -> int:
        """Absolute field index (super fields first), as OField expects."""
        chain, t = [], self.types[type_index]
        while True:
            chain.append(t)
            if t["super"] < 0:
                break
            t = self.types[t["super"]]
        fields = [f for t in reversed(chain) for f in t["fields"]]
        return [self.string(n) for n, _ in fields].index(name)

    def binding(self, type_index: int, name: str) -> int:
        """Function index bound to a static field of a class object ($Main.f)."""
        fid = self.field_index(type_index, name)
        for field, findex in self.types[type_index]["bindings"]:
            if field == fid:
                return findex
        raise KeyError(name)

    def function_by_findex(self, findex: int) -> dict:
        return next(f for f in self.functions if f["findex"] == findex)

    def prim_type(self, kind: int) -> int:
        return next(i for i, t in enumerate(self.types) if t["kind"] == kind)
