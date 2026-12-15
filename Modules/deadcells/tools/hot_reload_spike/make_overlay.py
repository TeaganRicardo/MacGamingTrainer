#!/usr/bin/env python3
"""Derive the spike's patched bytecode the way the Dead Cells overlay is built.

Keeps every function, type and global index of the stock file, appends one
int constant and one i32 global, and replaces Main.f's body in place:

    f(x) = 1000 + (++newGlobal) + Main.counter + Main.bonus() + Main.thing.v

so one result proves: the new body runs, a new global persists, an existing
class static is shared with the running module, an unchanged function is
still callable, and an object created before the patch is read correctly.
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import hlbc  # noqa: E402
from hlbc import OP, HI32  # noqa: E402


def debug_bytes(original: bytes, nops: int) -> bytes:
    """One file marker, one absolute line, then 'same line' for each op."""
    out = bytearray()
    if original and original[0] & 1:
        out += original[:2]  # keep the original source file index
    out += bytes([(1 & 31) << 3, 0, 0])  # absolute line 1
    out += bytes([4]) * (nops - 1)  # curline += 0, one op each
    return bytes(out)


def build(source: bytes) -> bytes:
    code = hlbc.Code.parse(source)
    main_cls = code.obj_type("$Main")
    thing = code.obj_type("Thing")
    i32 = code.prim_type(HI32)
    main_global = code.types[code.obj_type("Main")]["global"] - 1
    f = code.function_by_findex(code.binding(main_cls, "f"))
    bonus = code.binding(main_cls, "bonus")

    code.ints.append(1000)
    k1000 = len(code.ints) - 1
    code.globals.append(i32)
    new_global = len(code.globals) - 1

    regs = f["regs"]

    def reg(kind):
        regs.append(kind)
        return len(regs) - 1

    rn, rm, rc, rb, rt, rv, rk = (reg(kind) for kind in (i32, main_cls, i32, i32, thing, i32, i32))
    f["ops"] = [
        (OP["GetGlobal"], rn, new_global),
        (OP["Incr"], rn),
        (OP["SetGlobal"], new_global, rn),
        (OP["GetGlobal"], rm, main_global),
        (OP["NullCheck"], rm),
        (OP["Field"], rc, rm, code.field_index(main_cls, "counter")),
        (OP["Call0"], rb, bonus),
        (OP["Field"], rt, rm, code.field_index(main_cls, "thing")),
        (OP["NullCheck"], rt),
        (OP["Field"], rv, rt, code.field_index(thing, "v")),
        (OP["Int"], rk, k1000),
        (OP["Add"], rk, rk, rn),
        (OP["Add"], rk, rk, rc),
        (OP["Add"], rk, rk, rb),
        (OP["Add"], rk, rk, rv),
        (OP["Ret"], rk),
    ]
    f["debug"] = debug_bytes(f["debug"], len(f["ops"]))
    f["assigns"] = []
    patched = code.serialise()
    hlbc.Code.parse(patched)  # must still parse
    print(f"patched findex {f['findex']} (Main.f); new global {new_global}; nglobals {len(code.globals)}")
    return patched


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("stock", type=Path)
    parser.add_argument("patched", type=Path)
    args = parser.parse_args()
    args.patched.write_bytes(build(args.stock.read_bytes()))


if __name__ == "__main__":
    main()
