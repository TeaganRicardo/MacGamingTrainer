"""Verify the pure-Python HL 1.10 codec, C <-> HL bridge ABI, and globals-based Boot.update."""

from __future__ import annotations

import base64
import json
import os
import platform
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
TOOLS = ROOT / "Modules" / "deadcells" / "tools"
NATIVE = ROOT / "Modules" / "deadcells" / "native"
sys.path[:0] = [str(TOOLS)]

from build_live_boot import (  # noqa: E402
    DC_RESP_MALFORMED,
    DC_RESP_NONE,
    DC_RESP_READY,
    DC_RESP_WAITING,
    DIRECT_BRIDGE_GLOBALS,
    DIRECT_OVERLAY_ABI_VERSION,
    FILE_IO_FINDEXES,
    LiveUpdate,
)
from opcode_patch import splice  # noqa: E402
from overlay_fields import (  # noqa: E402
    BOSS_RUNES, EDITABLE, FACTOR_LOCKS, FORGE_TIERS, PROFILE_EDITS, PROFILE_UPGRADES, REQUEST_HEADER, RUN_LOCKS,
    SESSION_PLACEHOLDER, SET_METRIC_LOCK,
)
from profile_edits import edit_profile  # noqa: E402
from hl_bytecode import (  # noqa: E402
    Bytecode,
    DebugInfo,
    EnumConstruct,
    EnumDef,
    FieldDef,
    Float64,
    Fun,
    Function,
    HBOOL,
    HBYTES,
    HDYN,
    HENUM,
    HF64,
    HFUN,
    HI32,
    HOBJ,
    HREF,
    HVOID,
    Int32,
    NativeDef,
    Obj,
    Opcode,
    ParamTypeDef,
    ProtoDef,
    Reg,
    RegList,
    Type,
    VarInt,
    _Reader,
    _read_opcode,
    _skip_debug_bytes,
    decode_debug_bytes,
    encode_debug_pairs,
    sIndex,
    tIndex,
)


def _make_synthetic_bytecode() -> Bytecode:
    """Build a minimal valid HashLink 1.10 v4 bytecode module covering all Direct bridge types."""
    code = Bytecode()
    code.version = VarInt(4)
    code.flags = VarInt(1)
    code.entrypoint = VarInt(6130)
    code.ints = [Int32(0), Int32(0), Int32(1)]
    code.floats = [Float64(struct.pack("<d", 0.0)), Float64(struct.pack("<d", 0.0))]
    for _ in range(65):
        code.floats.append(Float64(struct.pack("<d", 1.5)))
    code._strings_bytes = [b""]
    code.strings = [""]
    code._string_index = {"": 0}
    code.debugfiles = [b"Boot.hx"]

    def add_str(text: str) -> sIndex:
        return code.add_string(text)

    # Stock primitive types up to index 14 (matching hlboot.dat indices).
    # 0=HVOID, 3=HI32, 6=HF64, 7=HBOOL, 9=HDYN, 13=String(HOBJ), 14=HBYTES.
    code.types = [Type(HVOID, None) for _ in range(15)]
    code.types[3] = Type(HI32, None)
    code.types[6] = Type(HF64, None)
    code.types[7] = Type(HBOOL, None)
    code.types[9] = Type(HDYN, None)
    code.types[14] = Type(HBYTES, None)

    def add_type(item: Type) -> int:
        code.types.append(item)
        return len(code.types) - 1

    def add_obj(name: str, fields: list[tuple[str, int]], *, proto: list[ProtoDef] | None = None) -> int:
        obj = Obj(
            name=add_str(name),
            super=tIndex(-1),
            global_value=VarInt(0),
            fields=[FieldDef(add_str(fname), tIndex(ftype)) for fname, ftype in fields],
            proto=proto or [],
            bindings=[],
        )
        return add_type(Type(HOBJ, obj))

    # Type 13: String
    code.types[13] = Type(
        HOBJ,
        Obj(
            name=add_str("String"),
            super=tIndex(-1),
            global_value=VarInt(0),
            fields=[FieldDef(add_str("bytes"), tIndex(14)), FieldDef(add_str("length"), tIndex(3))],
            proto=[],
            bindings=[],
        ),
    )

    t_ref_f64 = add_type(Type(HREF, ParamTypeDef(tIndex(6))))
    t_null_bool = add_type(Type(HREF, ParamTypeDef(tIndex(7))))
    t_bytes = add_obj("haxe.io.Bytes", [("length", 3), ("b", 14)])
    add_obj("libs.heaps.slib.HSprite", [])
    def methods(owner: int, **findexes: int) -> None:
        code.types[owner].definition.proto = [
            ProtoDef(add_str(name), VarInt(findex), VarInt(-1)) for name, findex in findexes.items()
        ]

    t_array = add_obj("hl.types.ArrayObj", [("length", 3), ("array", 9)])
    t_int_map = add_obj("haxe.ds.IntMap", [])
    t_profile = add_obj("tool.ItemMetaManager", [("permanentItems", t_array), ("forgeInvestedCells", t_int_map)])
    add_obj("tool.ItemProgress", [])
    t_booth = add_obj("en.inter.ShopBooth", [])
    t_item = add_obj("tool.InventItem", [])
    t_inventory = add_obj("tool.Inventory", [])
    t_map = add_obj("tool.LevelMap", [("id", 13)])
    t_level = add_obj("pr.Level", [("map", t_map)])
    t_user = add_obj("User", [("itemMeta", t_profile), ("bossRuneActivated", 3)])
    t_cd = add_obj("Cooldown", [("fastCheck", 3)])
    t_affect = add_obj("Affect", [("t", 6)])
    t_data = add_obj("tool.GameData", [("money", 3), ("curRunId", 3)])
    t_hero = add_obj(
        "en.Hero",
        [
            ("life", 3),
            ("maxLife", 3),
            ("invisibilityTimer", 6),
            ("cd", t_cd),
            ("_level", t_level),
            ("inventory", t_inventory),
            ("curseCounter", 3),
            ("destroyed", 7),
        ],
    )
    t_game = add_obj("pr.Game", [("hero", t_hero), ("data", t_data), ("user", t_user), ("subLevels", t_array)])
    t_game_cls = add_obj("pr.$Game", [("ME", t_game)])
    t_main = add_obj("Main", [("user", t_user), ("waitToSave", 7)])
    t_main_cls = add_obj("$Main", [("ME", t_main)])
    methods(t_array, remove=61)
    methods(t_int_map, set=338)
    methods(t_user, br_setActivated=219)
    methods(t_hero, overrideMaxLife=1957)
    methods(t_level, set_mobsLeftCount=2314)
    methods(t_profile, unlockItem=5547, relockItem=5548, f_getMaxCells=5576)

    # Add an enum type to exercise enum round-tripping in hl_bytecode.py.
    add_type(
        Type(
            HENUM,
            EnumDef(
                name=add_str("TestCapture"),
                global_value=VarInt(0),
                constructs=[EnumConstruct(add_str(""), [tIndex(t_hero), tIndex(t_booth)])],
            ),
        )
    )

    # Enough stock globals for 429 = pr.$Game and 458 = $Main.
    code.global_types = [tIndex(3) for _ in range(459)]
    code.global_types[429] = tIndex(t_game_cls)
    code.global_types[458] = tIndex(t_main_cls)

    def add_fn(findex: int, arg_types: list[int], ret_type: int, ops: list[Opcode] | None = None, regs: list[int] | None = None) -> Function:
        ft = add_type(Type(HFUN, Fun([tIndex(a) for a in arg_types], tIndex(ret_type))))
        fn_ops = ops if ops is not None else [Opcode("Ret", {"ret": Reg(0)})]
        fn_regs = [tIndex(r) for r in (regs if regs is not None else [ret_type])]
        dbg = DebugInfo(encode_debug_pairs([(0, i + 1) for i in range(len(fn_ops))]), len(fn_ops))
        fn = Function(tIndex(ft), VarInt(findex), fn_regs, fn_ops, dbg, [])
        code._fn_by_findex[findex] = fn
        code.functions.append(fn)
        return fn

    # Boot.update (fn 6130) + helper signatures used by _emit_globals_intake / apply_field.
    add_fn(6130, [3, 6], 0, [Opcode("Ret", {"ret": Reg(0)})], [3, 6, 0])
    add_fn(313, [t_bytes, 3], 3)  # Bytes.getInt32
    add_fn(1991, [t_hero, 3, 3], 0)  # Hero.setLifeAndRally
    add_fn(448, [t_inventory, 13], 3)  # Inventory.countItemKind
    add_fn(552, [13, 9], t_item)
    add_fn(422, [t_inventory, t_item], 0)
    add_fn(434, [t_inventory, 13], 7)
    add_fn(1961, [t_hero], 0)
    add_fn(2172, [t_hero], 0)
    add_fn(2029, [t_hero, 3, 9, t_null_bool, 9], 0)
    add_fn(2028, [t_hero, 3], 0)
    add_fn(664, [t_game], 7)  # Game.hasCinematic
    add_fn(880, [t_hero, 3, 9], t_affect)  # Entity.getAffect
    add_fn(873, [t_hero, 3], 7)  # Entity.hasAffect
    add_fn(340, [3, 3], 7)  # fastCheck
    add_fn(2083, [t_hero, 3, 6, t_ref_f64, 9], 0)  # Entity.setAffectS
    add_fn(1976, [t_hero, 3, t_null_bool], 0)  # Hero.addMoney
    add_fn(1977, [t_hero, 3, t_null_bool], 0)  # Hero.removeMoney
    for findex, arguments, result in (
        (61, [t_array, 9], 7), (219, [t_user, 3], 0), (222, [t_user], 3), (223, [t_user], 3), (233, [t_user], 7),
        (338, [t_int_map, 3, 9], 0), (1957, [t_hero, 3], 0), (2312, [t_level], 3), (2313, [t_level], 3),
        (2314, [t_level, 3], 3), (5546, [t_profile, 13], 7), (5547, [t_profile, 13], 7), (5548, [t_profile, 13], 0),
        (5559, [t_profile, 13], 7), (5560, [t_profile, 13], 7), (5576, [t_profile, 3], 6),
    ):
        add_fn(findex, arguments, result)
    add_fn(9999, [3], 3, [Opcode("Nop", {}), Opcode("Ret", {"ret": Reg(0)})], [3])  # Unchanged fn to test stubbing

    # Add one native to test native table round-trip.
    native_type = add_type(Type(HFUN, Fun([], tIndex(0))))
    code.natives.append(NativeDef(add_str("std"), add_str("sys_time"), tIndex(native_type), VarInt(10000)))
    code.constants.append((0, [0]))

    # Populate section_offsets via round-trip.
    raw = code.serialise()
    return Bytecode.from_bytes(raw)


def _make_hotpatch_bytecode() -> tuple[bytes, bytes]:
    """Build a minimal valid HL 1.10 stock/overlay pair for the real-HL hot-patch fixture.

    The stock module has a String class whose ``__compare`` prototype (findex 1)
    is populated by the fixture, so rt->compareFun becomes a native code pointer;
    the patched Boot.update (findex 2) compares two String registers with JEq,
    forcing jit.c:2126/2141 through the compareFun path.

    It then creates a StockFirst and an OverlayFirst and calls a method on each.
    Neither class has an instance when the overlay is installed; the fixture
    creates the first StockFirst from stock code and leaves the first
    OverlayFirst to the overlay.
    """
    code = Bytecode()
    code.version = VarInt(4)
    code.flags = VarInt(1)
    code.entrypoint = VarInt(2)
    code.ints = [Int32(0)]
    code._int_index = {0: 0}
    code.floats = [Float64(struct.pack("<d", 0.0))]
    code._strings_bytes = [b""]
    code.strings = [""]
    code._string_index = {"": 0}
    code.debugfiles = [b"Boot.hx"]

    def add_str(value: str) -> sIndex:
        return code.add_string(value)

    # 0 void, 1 i32, 2 hbytes, 3 hdyn, 4 String, 5 Unproto, 6 compare fun, 7 boot fun,
    # 8 StockFirst, 9 its method fun, 10 OverlayFirst, 11 its method fun.
    code.types = [Type(HVOID, None), Type(HI32, None), Type(HBYTES, None), Type(HDYN, None)]
    t_string = len(code.types)
    code.types.append(Type(HOBJ, Obj(
        name=add_str("String"), super=tIndex(-1), global_value=VarInt(0),
        fields=[FieldDef(add_str("bytes"), tIndex(2)), FieldDef(add_str("length"), tIndex(1))],
        proto=[ProtoDef(add_str("__compare"), VarInt(1), VarInt(0))], bindings=[])))
    t_unproto = len(code.types)
    code.types.append(Type(HOBJ, Obj(
        name=add_str("Unproto"), super=tIndex(-1), global_value=VarInt(0),
        fields=[FieldDef(add_str("f"), tIndex(1))], proto=[],
        bindings=[(VarInt(0), VarInt(1))])))
    t_cmp_fun = len(code.types)
    code.types.append(Type(HFUN, Fun([tIndex(t_string), tIndex(3)], tIndex(1))))
    t_boot_fun = len(code.types)
    code.types.append(Type(HFUN, Fun([tIndex(t_string), tIndex(t_string)], tIndex(1))))
    late_classes: list[tuple[int, int]] = []
    for findex, name in ((3, "StockFirst"), (4, "OverlayFirst")):
        t_class = len(code.types)
        code.types.append(Type(HOBJ, Obj(
            name=add_str(name), super=tIndex(-1), global_value=VarInt(0), fields=[],
            proto=[ProtoDef(add_str("poke"), VarInt(findex), VarInt(0))], bindings=[])))
        code.types.append(Type(HFUN, Fun([tIndex(t_class)], tIndex(1))))
        late_classes.append((findex, t_class))
    t_stock_first, t_overlay_first = (t_class for _, t_class in late_classes)

    def add_fn(findex: int, type_index: int, regs: list[int], ops: list[Opcode]) -> None:
        dbg = DebugInfo(encode_debug_pairs([(0, i + 1) for i in range(len(ops))]), len(ops))
        fn = Function(tIndex(type_index), VarInt(findex), [tIndex(r) for r in regs], ops, dbg, [])
        code._fn_by_findex[findex] = fn
        code.functions.append(fn)

    add_fn(0, t_boot_fun, [1], [Opcode("Int", {"dst": Reg(0), "ptr": VarInt(0)}),
                                Opcode("Ret", {"ret": Reg(0)})])
    add_fn(1, t_cmp_fun, [t_string, 3, 1], [Opcode("Int", {"dst": Reg(2), "ptr": VarInt(0)}),
                                             Opcode("Ret", {"ret": Reg(2)})])
    add_fn(2, t_boot_fun, [t_string, t_string, 1, t_stock_first, t_overlay_first, 1], [
        Opcode("Int", {"dst": Reg(2), "ptr": VarInt(0)}),
        Opcode("JEq", {"a": Reg(0), "b": Reg(1), "offset": VarInt(1)}),
        Opcode("Int", {"dst": Reg(2), "ptr": VarInt(0)}),
        Opcode("New", {"dst": Reg(3)}),
        Opcode("CallMethod", {"dst": Reg(5), "field": VarInt(0), "args": RegList([Reg(3)])}),
        Opcode("New", {"dst": Reg(4)}),
        Opcode("CallMethod", {"dst": Reg(5), "field": VarInt(0), "args": RegList([Reg(4)])}),
        Opcode("Ret", {"ret": Reg(2)}),
    ])
    for findex, t_class in late_classes:
        add_fn(findex, t_class + 1, [t_class, 1], [Opcode("Int", {"dst": Reg(1), "ptr": VarInt(0)}),
                                                   Opcode("Ret", {"ret": Reg(1)})])
    code.global_types = [tIndex(1)]
    stock_raw = code.serialise()
    overlay = Bytecode.from_bytes(stock_raw)
    overlay.stub_unchanged_functions({1, 2})
    overlay.global_types.extend([
        tIndex(1), tIndex(2), tIndex(1), tIndex(1), tIndex(1), tIndex(1), tIndex(t_string), tIndex(1),
    ])
    return stock_raw, overlay.serialise()


class _MiniVM:
    """Execute actual HashLink opcodes emitted by LiveUpdate."""

    def __init__(self, code: Bytecode, update: LiveUpdate, *, raise_on_call: int | None = None) -> None:
        self.code = code
        self.update = update
        self.globals: dict[int, object] = {}
        for idx, gtype in enumerate(code.global_types):
            kind = code.types[gtype.value].kind
            self.globals[idx] = False if kind == HBOOL else (0 if kind == HI32 else None)
        self.calls: list[tuple[int, tuple[object, ...]]] = []
        self.raise_on_call = raise_on_call
        self.callbacks = []
        self.natives: dict[int, object] = {}

    def run(self, ops: list[Opcode], reg_types: list[tIndex], *, start=0, args=None, stop=None):
        regs = dict(args or {})
        pc = start
        while pc < len(ops) and pc != stop:
            op = ops[pc]
            pc += 1
            df = {k: v.value for k, v in op.df.items()}
            name = op.op
            if name == "Label":
                continue
            if name == "GetGlobal":
                regs[df["dst"]] = self.globals[df["global"]]
            elif name == "SetGlobal":
                self.globals[df["global"]] = regs[df["src"]]
            elif name == "Incr":
                regs[df["dst"]] = int(regs[df["dst"]]) + 1
            elif name == "Decr":
                regs[df["dst"]] -= 1
            elif name == "NullCheck":
                assert regs[df["reg"]] is not None
            elif name == "Null":
                regs[df["dst"]] = None
            elif name == "Bool":
                regs[df["dst"]] = bool(df["value"])
            elif name == "Int":
                regs[df["dst"]] = self.code.ints[df["ptr"]].value
            elif name == "Float":
                regs[df["dst"]] = self.code.floats[df["ptr"]].value
            elif name == "String":
                regs[df["dst"]] = self.code.strings[df["ptr"]]
            elif name == "Mov":
                regs[df["dst"]] = regs[df["src"]]
            elif name == "New":
                regs[df["dst"]] = {}
            elif name == "Field":
                regs[df["dst"]] = regs[df["obj"]][df["field"]]
            elif name == "GetThis":
                regs[df["dst"]] = regs[0][df["field"]]
            elif name == "SetField":
                regs[df["obj"]][df["field"]] = regs[df["src"]]
            elif name == "Sub":
                regs[df["dst"]] = regs[df["a"]] - regs[df["b"]]
            elif name == "Add":
                regs[df["dst"]] = regs[df["a"]] + regs[df["b"]]
            elif name == "ToSFloat":
                regs[df["dst"]] = float(regs[df["src"]])
            elif name == "ToInt":
                regs[df["dst"]] = int(regs[df["src"]])
            elif name in ("ToDyn", "SafeCast", "ToVirtual"):
                regs[df["dst"]] = regs[df["src"]]
            elif name == "Mul":
                regs[df["dst"]] = regs[df["a"]] * regs[df["b"]]
            elif name == "SDiv":
                regs[df["dst"]] = regs[df["a"]] / regs[df["b"]]
            elif name == "GetArray":
                regs[df["dst"]] = regs[df["array"]][regs[df["index"]]]
            elif name == "Ref":
                regs[df["dst"]] = [regs[df["src"]]]
            elif name == "JNull":
                if regs[df["reg"]] is None:
                    pc += df["offset"]
            elif name == "JNotNull":
                if regs[df["reg"]] is not None:
                    pc += df["offset"]
            elif name == "JFalse":
                if not regs[df["cond"]]:
                    pc += df["offset"]
            elif name == "JTrue":
                if regs[df["cond"]]:
                    pc += df["offset"]
            elif name in ("JEq", "JNotEq"):
                a, b = regs[df["a"]], regs[df["b"]]
                equal = a is b if isinstance(a, dict) else a == b
                if equal == (name == "JEq"):
                    pc += df["offset"]
            elif name == "JSLt":
                if regs[df["a"]] < regs[df["b"]]:
                    pc += df["offset"]
            elif name == "JSGt":
                if regs[df["a"]] > regs[df["b"]]:
                    pc += df["offset"]
            elif name == "JSGte":
                if regs[df["a"]] >= regs[df["b"]]:
                    pc += df["offset"]
            elif name == "JNotGte":
                if not (regs[df["a"]] >= regs[df["b"]]):
                    pc += df["offset"]
            elif name == "JNotLt":
                if not (regs[df["a"]] < regs[df["b"]]):
                    pc += df["offset"]
            elif name == "JAlways":
                pc += df["offset"]
            elif name == "Ret":
                return regs
            elif name == "CallThis":
                self.callbacks.append(df["field"])
                regs[df["dst"]] = False
            elif name in ("Call0", "Call1", "Call2", "Call3", "Call4", "CallN"):
                fid = df["fun"]
                if name == "CallN":
                    args = tuple(regs[r.value] for r in df["args"])
                else:
                    nargs = int(name[4:])
                    args = tuple(regs[df[f"arg{i}"]] for i in range(nargs))
                self.calls.append((fid, args))
                if self.raise_on_call == fid:
                    raise RuntimeError(f"Simulated HL exception in fn {fid}")
                if fid in self.natives:
                    regs[df["dst"]] = self.natives[fid](*args)
                elif fid == 6007:  # Stock class membership; fixtures list actual virtual classes.
                    regs[df["dst"]] = args[1] in args[0].get("classes", ())
                elif fid == 1814:
                    regs[df["dst"]] = args[0].get("success", True)
                elif fid == 873:
                    regs[df["dst"]] = args[1] in args[0].get("affects", ())
                elif fid == 313:  # Bytes.getInt32(packet, offset)
                    pkt, offset = args
                    raw_buf = pkt[1]
                    regs[df["dst"]] = struct.unpack_from("<i", raw_buf, offset)[0]
                elif fid == 448:  # Inventory.countItemKind
                    regs[df["dst"]] = args[0].get(args[1][0], 0)
                elif fid == 552:
                    regs[df["dst"]] = args[0][0]
                elif fid == 422:
                    bag, item = args
                    bag[item] = bag.get(item, 0) + 1
                elif fid == 434:
                    bag, item = args[0], args[1][0]
                    regs[df["dst"]] = bag.get(item, 0) > 0
                    if regs[df["dst"]]:
                        bag[item] -= 1
                elif fid in (2029, 2028):
                    args[0][6] += args[1] if fid == 2029 else -args[1]
                elif fid == 1976:  # Hero.addMoney(hero, delta, silent)
                    self.game_data[0] += args[1]
                    regs[df["dst"]] = None
                elif fid == 1977:  # Hero.removeMoney(hero, delta, silent)
                    self.game_data[0] -= args[1]
                    regs[df["dst"]] = None
                else:
                    regs[df["dst"]] = False
            else:
                raise AssertionError(f"Unhandled opcode in MiniVM: {name}")
        return regs


def _shipped_overlay_functions():
    """Read the pinned recipe's real function records, without stock game assets."""
    recipe = json.loads((TOOLS.parent / "data/direct_overlay_patch.json").read_text())
    # The generator replaces the entire function section in one span.
    _, _, encoded = max(recipe["patches"], key=lambda patch: patch[1] - patch[0])
    reader = _Reader(base64.b64decode(encoded))
    functions = {}
    for _ in range(recipe["stockCounts"]["nfunctions"]):
        kind, findex, nregs, nops = (reader.index() for _ in range(4))
        regs = [tIndex(reader.index()) for _ in range(nregs)]
        ops = [_read_opcode(reader) for _ in range(nops)]
        debug = DebugInfo(_skip_debug_bytes(reader, nops), nops)
        assigns = [(VarInt(reader.index()), VarInt(reader.index())) for _ in range(reader.index())]
        if findex in (852, 6130):
            functions[findex] = Function(tIndex(kind), VarInt(findex), regs, ops, debug, assigns)
    assert reader.pos == reader.length and functions.keys() == {852, 6130}
    return functions, next(item["globalIndex"] for item in recipe["appendedGlobals"] if item["name"] == "lifeLock")


class DirectOverlayTests(unittest.TestCase):
    def test_stock_branch_and_debug_relocation_at_splice(self):
        # All signed relative edges, including forward and backward branches
        # into the seam, survive a real Function splice at each stock opcode.
        for anchor in range(5):
            for source in range(5):
                for target in range(6):
                    ops = [Opcode("Nop", {}) for _ in range(5)]
                    branch = Opcode("JAlways", {"offset": VarInt(target - source - 1)})
                    ops[source] = branch
                    debug = DebugInfo(b"", 5)
                    debug.value = [(0, line) for line in range(5)]
                    assignments = [(VarInt(0), VarInt(marker)) for marker in range(6)]
                    function = Function(tIndex(0), VarInt(0), [tIndex(3)], ops, debug, assignments)
                    function.regs.append(tIndex(3))
                    splice(function, anchor, [Opcode("Nop", {}), Opcode("Nop", {})])
                    relocated = source + 2 * (source >= anchor)
                    self.assertIs(function.ops[relocated], branch)
                    self.assertEqual(relocated + 1 + branch.df["offset"].value, target + 2 * (target > anchor))
                    self.assertEqual(function.debuginfo.value, [(0, line) for line in
                        [*range(anchor), anchor, anchor, *range(anchor, 5)]])
                    self.assertEqual([marker.value for _, marker in function.assigns],
                                     [marker + 2 * (marker > anchor) for marker in range(6)])
                    self.assertEqual((function.nops.value, function.nregs.value), (7, 2))

    def test_shipped_health_debit_guards(self):
        # Execute the actual shipped recipe's two life debit sites, rather
        # than reimplementing trainer logic or checking an existing patch index.
        functions, health_global = _shipped_overlay_functions()
        function = functions[852]
        entries = [index for index, op in enumerate(function.ops)
                   if op.op == "GetGlobal" and op.df["global"].value == health_global]
        self.assertEqual(len(entries), 2, "both native life debit sites must consult the toggle")
        # Start before the native damage accounting on all three actual
        # paths. The capped path jumps to the common guard; the uncapped
        # path falls through to it after calculating applied damage.
        single, common = entries
        single -= 2
        first = function.ops[single]
        self.assertEqual((first.op, first.df["field"].value), ("Field", 51))
        capped_jumps = [index for index, op in enumerate(function.ops)
                        if op.op == "JAlways" and index + 1 + op.df["offset"].value == common]
        self.assertEqual(len(capped_jumps), 1)
        entries = [single, capped_jumps[0] - 11, common - 7]
        for entry in entries[1:]:
            step = function.ops[entry]
            self.assertEqual((step.op, step.df["field"].value), ("GetThis", 51))
        # No frame heal; only the explicit health edit and the redraw of each maximum health edit.
        calls = [op.df["fun"].value for op in functions[6130].ops if op.df.get("fun") is not None]
        self.assertEqual(calls.count(1991), 1 + calls.count(1957))

        code = _make_synthetic_bytecode()
        # Existing stock constant indices used in the native settlement body.
        code.ints = [Int32(0) for _ in range(14)]
        code.ints[13] = Int32(1)
        update = LiveUpdate(code)
        for branch, entry in zip(("one-life", "capped", "uncapped"), entries):
            for enabled, owner, life, decrement in (
                (True, "local", 37, 9), (True, "local", 1, 100),
                (False, "local", 37, 9), (False, "local", 1, 1),
                (True, "other", 37, 9), (True, "missing", 37, 9),
                (True, "sceneMissing", 37, 9),
            ):
                with self.subTest(branch=branch, enabled=enabled, owner=owner, life=life, debit=decrement):
                    vm = _MiniVM(code, update)
                    target = {51: life, 122: False}
                    # A distinct same-valued entity is not the current Hero.
                    hero = target if owner == "local" else dict(target) if owner == "other" else None
                    vm.globals[429] = {5: None if owner == "sceneMissing" else {20: hero}}
                    vm.globals[health_global] = enabled
                    attack = {20: -1}
                    native_debit = 1 if branch == "one-life" else decrement
                    # Preserve the native shield and original-hit accounting.
                    accounted = 1 if branch == "one-life" else 2 + min(life, decrement)
                    vm.run(function.ops, function.regs, start=entry,
                           args={0: target, 1: attack, 2: None, 3: life, 4: 2, 11: decrement})
                    actual_debit = 0 if enabled and owner == "local" else native_debit
                    self.assertEqual(target[51], life - actual_debit)
                    self.assertEqual(attack[20], accounted)
                    self.assertEqual(vm.callbacks, [58, 64] if target[51] > 0 else [58, 59, 64, 66])

    def test_shipped_one_hit_phase_damage(self):
        # Run the generated recipe itself through the common native settlement.
        # The fixture deliberately starts after shield absorption; the previous
        # stock instruction is tested too, including its fully absorbed edge.
        functions, health_global = _shipped_overlay_functions()
        function = functions[852]
        recipe = json.loads((TOOLS.parent / "data/direct_overlay_patch.json").read_text())
        slots = {g["name"]: g["globalIndex"] for g in recipe["appendedGlobals"]}
        enabled_global = slots["oneHitKills"]
        (guard,) = [i for i, op in enumerate(function.ops)
                    if op.op == "GetGlobal" and op.df["global"].value == enabled_global]
        self.assertEqual((function.ops[guard-1].op, function.ops[guard-2].op), ("JSGte", "Int"))
        stock = next(i for i in range(guard, len(function.ops))
                     if function.ops[i].op == "Mov" and function.ops[i].df["dst"].value == 13
                     and function.ops[i].df["src"].value == 11)
        code = _make_synthetic_bytecode()
        code.ints = [Int32(0) for _ in range(162)]
        for index, value in {13: 1, 14: 2, 15: 3, 3: 4, 161: 44}.items():
            code.ints[index] = Int32(value)
        code.floats.extend([Float64(struct.pack("<d", 0.0))] * (121-len(code.floats)))
        for index, value in {28: .9, 2: .7, 35: .55, 49: .4, 120: .85}.items():
            code.floats[index] = Float64(struct.pack("<d", value))
        update = LiveUpdate(code)

        def table(*rows):
            return {0: len(rows), 1: [{1: level, 2: ratio} for level, ratio in rows]}

        def hit(*, life=100, maximum=100, classes=(), fields=None, enabled=True,
                owner="hero", success=True, shielded=False, stop_at_stock=False,
                potion=False, target_trap=False, damage=4):
            vm = _MiniVM(code, update)
            lvl = {20: "enemy"}
            hero = {25: lvl, 51: 100, 91: False, "affects": [44] if potion else []}
            target = {51: life, 53: maximum, 122: False, 25: lvl, 108: "enemy",
                      99: target_trap, "classes": [397, *classes], 55: .1, 56: .2}
            target.update(fields or {})
            source = {25: lvl, 118: hero} if owner == "summon" else hero if owner == "hero" else None
            attack = {7: source, 8: None, 20: -1, "success": success}
            vm.globals[429] = {5: {20: hero}}
            vm.globals[397] = 397
            for g in (341, 1564, 2860, 2526, 1575, 4112, 2586, 10113, 10114):
                vm.globals[g] = g
            vm.globals[slots["secondaryAttackScope"]] = attack if owner == "scoped" else None
            vm.globals[enabled_global] = enabled
            vm.globals[health_global] = False
            debit = 0 if shielded else damage
            regs = vm.run(function.ops, function.regs, start=guard-2,
                          args={0: target, 1: attack, 2: None, 3: life, 4: 2, 11: debit},
                          stop=stock if stop_at_stock else None)
            if stop_at_stock:
                self.assertEqual(regs[11], debit)
                self.assertEqual(vm.callbacks, [])
                return target[51]
            applied = life - target[51]
            self.assertEqual(attack[20], 2 + applied)
            self.assertEqual(vm.callbacks, [58, 64] if target[51] else [58, 59, 64, 66])
            return target[51]

        # Ordinary and capped enemies take their remaining HP; a disabled,
        # missed, unowned or trap hit enters the untouched stock cap route.
        self.assertEqual(hit(), 0)
        self.assertEqual(hit(owner="summon"), 0)
        self.assertEqual(hit(owner="scoped"), 0)
        self.assertEqual(hit(shielded=True), 100)
        for args in ({"enabled": False}, {"success": False}, {"owner": "other"}, {"target_trap": True}):
            self.assertEqual(hit(stop_at_stock=True, **args), 100)

        # Live phase rows (including Boss Rush mutations and skipped levels)
        # are authoritative. Rapid repeated hits cannot skip pending steps.
        rows = table((1, .75), (3, .5), (5, .25))
        for level, life, expected in ((1,100,74), (1,74,74), (2,74,74), (3,74,49),
                                      (4,49,49), (5,49,24), (6,24,0)):
            self.assertEqual(hit(life=life, classes=[341], fields={222:level,223:rows}), expected)
        self.assertEqual(hit(classes=[341], fields={222:1,223:table((1,.65))}), 64)
        self.assertEqual(hit(maximum=103, life=103, classes=[341], fields={222:1,223:table((1,.75))}), 77)
        self.assertEqual(hit(classes=[341], fields={222:0,223:table()}), 0)

        # Collector waits for native phase 4 and the real living Hero potion
        # condition; early lethal hits would restore the original life.
        for drinks, phase, expected in ((1,1,40),(2,2,55),(3,3,70),(4,3,100),(4,4,90)):
            self.assertEqual(hit(classes=[341,1564], fields={235:phase,248:drinks}), expected)
        self.assertEqual(hit(life=90, classes=[341,1564], fields={235:4,248:4}, potion=True), 0)
        self.assertEqual(hit(life=90, classes=[341,1564], fields={235:4,248:4}, potion=True, owner="summon"), 90)

        # King's Hand, Scarecrow, Giant Eye use their original owner state.
        for phase, life, expected in ((0,100,85),(1,85,40),(2,40,0)):
            self.assertEqual(hit(life=life, classes=[341,2860], fields={237:phase,239:None}), expected)
        self.assertEqual(hit(life=85, classes=[341,2860], fields={237:1,239:10114}), 85)
        for quarter, life, pending, expected in ((4,100,False,74),(3,74,True,74),
                                                (3,74,False,49),(2,49,False,24),(1,24,False,0)):
            self.assertEqual(hit(life=life, classes=[341,2526], fields={292:pending,293:quarter,294:4}), expected)
        for level, life, expected in ((1,100,74),(1,74,74),(2,74,49),(3,49,0)):
            self.assertEqual(hit(life=life, classes=[1575], fields={222:{222:level},227:table((1,.75),(2,.5))}), expected)

    def test_hl_bytecode_roundtrip_and_unchanged_function_stubbing(self):
        code = _make_synthetic_bytecode()
        raw = code.serialise()
        reparsed = Bytecode.from_bytes(raw)
        self.assertEqual(reparsed.serialise(), raw)

        # Debug info RLE round-trip across file switches, jumps, and repeats.
        sample_pairs = [(0, 1), (0, 1), (0, 1), (0, 5), (0, 100), (0, 100), (0, 2)]
        self.assertEqual(decode_debug_bytes(encode_debug_pairs(sample_pairs), len(sample_pairs)), sample_pairs)

        # Stubbing preserves nfunctions, order, findexes, and signatures.
        orig_sigs = [(f.findex.value, f.type.value) for f in reparsed.functions]
        stubbed = reparsed.stub_unchanged_functions({6130})
        self.assertEqual(stubbed, len(reparsed.functions) - 1)
        slim = Bytecode.from_bytes(reparsed.serialise())
        self.assertEqual([(f.findex.value, f.type.value) for f in slim.functions], orig_sigs)
        self.assertEqual(len(slim.fn(6130).ops), 1)
        self.assertEqual(len(slim.fn(9999).ops), 0)
        self.assertEqual(len(slim.fn(9999).regs), 0)

    def test_c_header_direct_overlay_abi_matches_python_and_compiles(self):
        header_path = NATIVE / "DirectOverlayABI.h"
        header = header_path.read_text(encoding="utf-8")

        def macro(name: str) -> int:
            match = re.search(rf"#define\s+{name}\s+(\d+)", header)
            self.assertIsNotNone(match, f"Missing macro {name} in DirectOverlayABI.h")
            return int(match.group(1))

        def enum_val(name: str) -> int:
            match = re.search(rf"\b{name}\s*=\s*(\d+)", header)
            self.assertIsNotNone(match, f"Missing enum {name} in DirectOverlayABI.h")
            return int(match.group(1))

        self.assertEqual(macro("DC_DIRECT_OVERLAY_ABI_VERSION"), DIRECT_OVERLAY_ABI_VERSION)
        self.assertEqual(macro("DC_DIRECT_BRIDGE_GLOBAL_COUNT"), len(DIRECT_BRIDGE_GLOBALS))
        self.assertEqual(enum_val("DC_RESP_NONE"), DC_RESP_NONE)
        self.assertEqual(enum_val("DC_RESP_READY"), DC_RESP_READY)
        self.assertEqual(enum_val("DC_RESP_WAITING"), DC_RESP_WAITING)
        self.assertEqual(enum_val("DC_RESP_MALFORMED"), DC_RESP_MALFORMED)

        expected_enums = (
            "DC_GLOBAL_REQ_SEQ",
            "DC_GLOBAL_REQ_BYTES",
            "DC_GLOBAL_REQ_LEN",
            "DC_GLOBAL_STARTED_SEQ",
            "DC_GLOBAL_RESP_SEQ",
            "DC_GLOBAL_RESP_STATUS",
            "DC_GLOBAL_RESP_TEXT",
            "DC_GLOBAL_FRAME_COUNT",
        )
        for index, name in enumerate(expected_enums):
            self.assertEqual(enum_val(name), index)

        # Syntax-check DirectOverlayABI.h (including LP64 _Static_asserts) if a C compiler is available.
        compiler = shutil.which("cc") or shutil.which("clang") or shutil.which("gcc")
        if compiler:
            with tempfile.TemporaryDirectory(prefix="mgt-dc-abi-") as tmp:
                probe = Path(tmp) / "probe.c"
                probe.write_text('#include "DirectOverlayABI.h"\nint ok(void) { return DC_DIRECT_OVERLAY_ABI_VERSION; }\n')
                subprocess.run(
                    [compiler, "-std=c11", "-Wall", "-Wextra", "-Werror", "-fsyntax-only", f"-I{NATIVE}", str(probe)],
                    check=True,
                )

    def test_malaise_uses_exact_observed_hero_even_in_same_run(self):
        code = _make_synthetic_bytecode()
        u = LiveUpdate(code)
        hero, data, inv, profile = (u.register(kind) for kind in
            ("en.Hero", "tool.GameData", "tool.Inventory", "tool.ItemMetaManager"))
        run, sequence = (u.register(3) for _ in range(2))
        u.metric_locks.observe_owner(hero, data, inv, profile, run, sequence)
        scope, u.instructions = u.instructions, []
        operation, target, owner, length = (u.register(3) for _ in range(4))
        packet, heal = u.register(14), u.register(3)
        scoped, stale, _ = u.guard_metric_owner(operation, target, packet, length, owner, heal)
        outputs = [u.new_global(3) for _ in range(3)]
        for slot, reg in zip(outputs, (operation, scoped, stale), strict=True):
            u.emit("SetGlobal", **{"global": slot, "src": reg})
        vm = _MiniVM(code, u)
        inventory, game_data, account = {}, {}, {}
        for serial, player in ((21, {"identity": 1}), (22, {"identity": 2})):
            vm.run(scope, u.function.regs, args={hero: player, data: game_data, inv: inventory,
                                                profile: account, run: 12, sequence: serial})
            self.assertEqual(vm.globals[u.metric_locks.owner_generation], serial)
        infection = EDITABLE["heroInfection"][0]
        for supplied, expected in ((21, (0, 1, 1)), (22, (infection, 1, 0))):
            vm.run(u.instructions, u.function.regs, args={operation: infection, target: supplied,
                owner: 22, length: REQUEST_HEADER.size, packet: None, heal: 1})
            self.assertEqual(tuple(vm.globals[x] for x in outputs), expected)

    def test_shipped_overlay_handles_every_editable_field(self):
        # A field the generator edits but the shipped recipe does not is an editor that does nothing.
        # Regenerate data/direct_overlay_patch.json from the installed game to fix a failure.
        functions, _ = _shipped_overlay_functions()
        handled = {op.df["fun"].value for op in functions[6130].ops if "fun" in op.df}
        self.assertLessEqual({61, 219, 338, 1957, 2314, 5547, 5548, 5576}, handled)

    def test_maximum_health_uses_the_stock_override(self):
        code = _make_synthetic_bytecode()
        u = LiveUpdate(code)
        hero, value, hud = u.register("en.Hero"), u.register(3), u.register(9)
        u.apply_field("maxLife", value, hero, None, None, hud, None)
        vm = _MiniVM(code, u)
        player = {0: 50, 1: 100}

        def override(target, maximum):
            target[0], target[1] = target[0] * maximum // target[1], maximum

        vm.natives[1957] = override
        vm.run(u.instructions, u.function.regs, args={hero: player, value: 400, hud: None})
        self.assertEqual((player, vm.calls), ({0: 50, 1: 100}, []), "the stock method needs the HUD")
        vm.run(u.instructions, u.function.regs, args={hero: player, value: 400, hud: {}})
        self.assertEqual(player, {0: 200, 1: 400})
        self.assertEqual(vm.calls, [(1957, (player, 400)), (1991, (player, 200, 0))])

    def test_profile_edits_follow_the_game_rules_and_request_a_save(self):
        # The stand-ins follow the stock methods: counts come from owned items,
        # the forge caps its counter, and Custom Mode replaces the difficulty.
        def scene(name, value, *, permanent=(), upgrades=(), active=0, custom=None, life=10, cost=150.0, cells=None):
            code = _make_synthetic_bytecode()
            u = LiveUpdate(code)
            user, profile, hero = u.register("User"), u.register("tool.ItemMetaManager"), u.register("en.Hero")
            target, infection = u.register(3), u.register(7)
            edit_profile(u, name, target, user, profile, hero, infection)
            shown = u.new_global(7)
            u.emit("SetGlobal", **{"global": shown, "src": infection})
            vm = _MiniVM(code, u)
            text = lambda item: item[0] if isinstance(item, dict) else item  # noqa: E731
            owned, unlocked, forge = list(permanent), list(upgrades), dict(cells or {})
            record = {0: owned, 1: forge}
            account = {0: record, 1: active}
            main = {0: account, 1: False}
            vm.globals[458] = {0: main}
            numbers = lambda items: sum(item.startswith("BossRune") for item in items)  # noqa: E731
            vm.natives = {
                222: lambda _: numbers(owned),
                223: lambda u_: u_[1] if custom is None else custom,
                219: lambda u_, v: u_.__setitem__(1, v),
                233: lambda u_: u_[1] == 5,
                5559: lambda _, item: text(item) in owned,
                5560: lambda _, item: owned.append(text(item)) or True,
                61: lambda items, item: items.remove(text(item)) or True,
                5546: lambda _, item: text(item) in unlocked,
                5547: lambda _, item: unlocked.append(text(item)) or True,
                5548: lambda _, item: unlocked.remove(text(item)),
                5576: lambda _, tier: cost,
                338: lambda table, tier, amount: table.__setitem__(tier, amount),
            }
            vm.run(u.instructions, u.function.regs, args={
                user: account, profile: record, hero: {0: life, 7: False}, target: value, infection: False})
            return owned, unlocked, forge, account[1], main[1], vm.globals[shown]

        self.assertEqual(scene("activeBossCells", 2, permanent=BOSS_RUNES[:3])[3:], (2, True, False))
        self.assertEqual(scene("activeBossCells", 5, permanent=BOSS_RUNES, active=1)[3:], (5, True, True))
        for refused in (dict(permanent=BOSS_RUNES[:1]), dict(permanent=BOSS_RUNES, custom=4),
                        dict(permanent=BOSS_RUNES, life=0)):
            self.assertEqual(scene("activeBossCells", 2, **refused)[3:], (0, False, False))

        self.assertEqual(scene("bossStemCells", 3, permanent=("LadderKey", "BossRune2"))[0],
                         ["LadderKey", "BossRune2", "BossRune1", "BossRune3"])
        self.assertEqual(scene("bossStemCells", 1, permanent=(*BOSS_RUNES, "TeleportKey"), active=1)[0],
                         ["BossRune1", "TeleportKey"])
        self.assertEqual(scene("bossStemCells", 0, permanent=BOSS_RUNES)[4], True)
        kept = scene("bossStemCells", 1, permanent=BOSS_RUNES[:3], active=2)
        self.assertEqual((kept[0], kept[4]), (list(BOSS_RUNES[:3]), False), "the difficulty in use stays owned")

        for name, items in PROFILE_UPGRADES.items():
            for before in range(len(items) + 1):
                for value in range(len(items) + 1):
                    result = scene(name, value, upgrades=("Flask1", *items[:before]))
                    self.assertEqual((result[1], result[4]), (["Flask1", *items[:value]], True))

        for name, tier in FORGE_TIERS.items():
            self.assertEqual(scene(name, 40, cells={tier: 90, 9: 1})[2], {tier: 40, 9: 1})
            self.assertEqual(scene(name, 99_999)[2], {tier: 150}, "never save more than the tier costs")
        self.assertEqual({*PROFILE_UPGRADES, *FORGE_TIERS, "activeBossCells", "bossStemCells"}, {*PROFILE_EDITS})

    def test_area_kills_write_the_remaining_counter_within_the_total(self):
        code = _make_synthetic_bytecode()
        u = LiveUpdate(code)
        game, stage, kills = u.register("pr.Game"), u.register("pr.Level"), u.register(3)
        refused = u.set_area_kills(game, stage, kills)
        written = u.new_global(7)
        done = u.register(7)
        u.emit("Bool", dst=done, value=True)
        u.emit("SetGlobal", **{"global": written, "src": done})
        for jump in refused:
            u.jump_to(jump, len(u.instructions))
        for value, levels, expected in ((0, 1, 43), (40, 1, 3), (43, 1, 0), (44, 1, None), (-1, 1, None), (5, 0, None)):
            vm = _MiniVM(code, u)
            left = []
            vm.natives = {2312: lambda _: 43, 2314: lambda _, count: left.append(count) or count}
            vm.run(u.instructions, u.function.regs, args={
                game: {3: {0: levels, 1: [{}] * levels}}, stage: {}, kills: value})
            self.assertEqual((left, vm.globals[written]), ([] if expected is None else [expected], expected is not None))

    def test_writes_refuse_a_method_with_another_name(self):
        update = LiveUpdate(_make_synthetic_bytecode())
        self.assertEqual(update.native(1957, "en.Hero.overrideMaxLife"), 1957)
        with self.assertRaises(ValueError):
            update.native(1991, "en.Hero.overrideMaxLife")

    def test_metric_lock_commands_and_idle_frames(self):
        code = _make_synthetic_bytecode()
        u = LiveUpdate(code)
        locks = u.metric_locks
        hero, data, inv = u.register("en.Hero"), u.register("tool.GameData"), u.register("tool.Inventory")
        target, value, length, offered_owner = (u.register(3) for _ in range(4))
        locks.command(u.constant(SET_METRIC_LOCK), target, value, length,
                      u.get(data, "curRunId"), hero, inv, u.literal("blocked"),
                      offered_owner, u.constant(21))
        command, u.instructions = u.instructions, []
        locks.maintain(hero, data)
        frame, u.instructions = u.instructions, []
        locks.clear(all_effects=True)
        clear = u.instructions
        vm = _MiniVM(code, u)
        bag = {"BrutalityUp": 3, "TacticUp": 1, "SurvivalUp": 2, "QuarterUp": 0}
        player, run = {4: {0: {}}, 5: bag, 6: 0}, {1: 9}
        # The actual emitted owner witness stays stable on fresh reads of one
        # native object, but changes for a distinct inventory with equal contents.
        u.instructions = []
        profile, sequence = u.register("tool.ItemMetaManager"), u.register(3)
        locks.observe_owner(hero, data, inv, profile, u.get(data, "curRunId"), sequence)
        scope = u.instructions
        profile_obj = {}
        for seq, inventory, expected in [(21, bag, 21), (22, bag, 21), (23, dict(bag), 23)]:
            vm.run(scope, u.function.regs, args={hero: player, data: run, inv: inventory,
                                                profile: profile_obj, sequence: seq})
            self.assertEqual(vm.globals[locks.owner_generation], expected)

        def execute(ops, name="curseCounter", encoded=0, owner=21):
            vm.run(ops, u.function.regs, args={hero: player, data: run, inv: bag,
                                               target: EDITABLE[name][0], value: encoded,
                                               length: REQUEST_HEADER.size + (4 if name in RUN_LOCKS else 0),
                                               offered_owner: owner})

        execute(frame)
        self.assertEqual(vm.calls, [])
        execute(command, "curseCounter", 1, owner=20)  # stale exact owner, same run/value
        self.assertEqual(vm.globals[locks.targets["curseCounter"]], 0)
        execute(command, "curseCounter", 3)  # stale value, no write
        self.assertEqual(vm.globals[locks.targets["curseCounter"]], 0)
        for name, actual in zip(RUN_LOCKS, [4, 2, 3, 0, 0], strict=True):
            execute(command, name, actual + 1)
            self.assertEqual(vm.globals[locks.targets[name]], actual + 1)
        vm.calls.clear()
        execute(frame)
        self.assertTrue(all(fid == 448 for fid, _ in vm.calls), "an unchanged lock must not mutate inventory")
        player[6] = 5
        bag.update(BrutalityUp=1, TacticUp=2, QuarterUp=1)
        execute(frame)
        self.assertEqual(player[6], 0)
        self.assertEqual(bag, {"BrutalityUp": 3, "TacticUp": 1, "SurvivalUp": 2, "QuarterUp": 0})
        self.assertEqual(sum(fid == 1961 for fid, _ in vm.calls), 2)
        execute(command, "curseCounter", 0)
        player[6] = 3
        execute(frame)
        self.assertEqual(player[6], 3)
        execute(command, "curseCounter", 4)
        player[6] = 1
        execute(frame)
        self.assertEqual(player[6], 3)
        # A throw inside a native setter leaves no target to retry.
        player[6] = 5
        vm.raise_on_call = 2028
        with self.assertRaises(RuntimeError):
            execute(frame)
        vm.raise_on_call = None
        execute(frame)
        self.assertEqual(player[6], 5)
        self.assertEqual(vm.globals[locks.targets["curseCounter"]], 0)
        # No journal command is needed for a replacement owner to retire the targets.
        for replacement in ("inventory", "run", "menu"):
            execute(command, "brutalityTier", 5)
            if replacement == "inventory":
                player[5] = dict(bag)
            elif replacement == "run":
                run[1] += 1
            else:
                player = None
            execute(frame)
            self.assertIsNone(vm.globals[locks.owner])
            self.assertTrue(all(vm.globals[locks.targets[name]] == 0 for name in RUN_LOCKS))
            player = {4: {0: {}}, 5: bag, 6: 3}
        for name, raw in zip(FACTOR_LOCKS, [125, 150, 2], strict=True):
            slot = u.enemy_cell_bonus if name == "cellsMultiplier" else u.multiplier_slots[name]
            execute(command, name, raw + 1)
            self.assertEqual(vm.globals[slot], 1 if name == "cellsMultiplier" else raw)
            execute(command, name, 0)
            self.assertEqual(vm.globals[slot], 0 if name == "cellsMultiplier" else 100)
            execute(command, name, 9999)
            self.assertEqual(vm.globals[locks.targets[name]], 0)
            execute(command, name, raw + 1)
        execute(clear)
        self.assertTrue(all(vm.globals[slot] == 0 for slot in locks.targets.values()))

    def test_globals_bridge_state_machine_native_money_and_hard_rule_2(self):
        code = _make_synthetic_bytecode()
        stock_nglobals = len(code.global_types)
        update = LiveUpdate(code)

        # Verify the 8 fixed bridge globals sit at stock_nglobals + 0..7.
        self.assertEqual(update.req_seq, stock_nglobals + 0)
        self.assertEqual(update.req_bytes, stock_nglobals + 1)
        self.assertEqual(update.req_len, stock_nglobals + 2)
        self.assertEqual(update.started_seq, stock_nglobals + 3)
        self.assertEqual(update.resp_seq, stock_nglobals + 4)
        self.assertEqual(update.resp_status, stock_nglobals + 5)
        self.assertEqual(update.resp_text, stock_nglobals + 6)
        self.assertEqual(update.frame_count, stock_nglobals + 7)

        (
            _game, hero, data, _stage, _map_data, _inventory, _user, profile,
            _packet, _length, (_seq, operation, argument, _expected_run, _expected_target),
            req_seq, waiting_jumps, malformed_jumps,
        ) = update._emit_globals_intake()
        profile_gen = update.profile_token(profile, req_seq)
        # Op 1 = money: exercises native Hero.addMoney / removeMoney (1976 / 1977)
        # rather than bare data.money writes (HUD parity proved in #1719).
        not_money = update.emit("JNotEq", a=operation, b=update.constant(1), offset=0)
        update.apply_field("money", argument, hero, data, None, None, None)
        update.jump_to(not_money, len(update.instructions))
        receipt = update.literal("ok-receipt")
        update._emit_globals_reply(req_seq, receipt, waiting_jumps, malformed_jumps)
        for jump in update.return_jumps:
            update.jump_to(jump, len(update.instructions))

        # Verify ZERO disk file I/O opcodes or SESSION_PLACEHOLDER strings exist.
        for op in update.instructions:
            fun = op.df.get("fun")
            if fun is not None:
                self.assertNotIn(fun.value, FILE_IO_FINDEXES)
        for text in code.strings:
            self.assertNotIn(SESSION_PLACEHOLDER, text)

        ops = list(update.instructions)
        vm = _MiniVM(code, update)

        # 1. Idle frame on title menu: frameCount increments, nothing dispatched.
        vm.globals[429] = {0: None}  # pr.$Game.ME = null
        vm.run(ops, update.function.regs)
        self.assertEqual(vm.globals[update.frame_count], 1)
        self.assertEqual(vm.globals[update.resp_seq], 0)
        self.assertEqual(vm.globals[update.resp_status], DC_RESP_NONE)

        # 2. Request on title menu (not in run) -> fast 1-frame DC_RESP_WAITING.
        pkt_status = REQUEST_HEADER.pack(1, 0, 0, 0, 0)
        vm.globals[update.req_bytes] = pkt_status
        vm.globals[update.req_len] = len(pkt_status)
        vm.globals[update.req_seq] = 1
        vm.run(ops, update.function.regs)
        self.assertEqual(vm.globals[update.frame_count], 2)
        self.assertEqual(vm.globals[update.started_seq], 1)
        self.assertEqual(vm.globals[update.resp_seq], 1)
        self.assertEqual(vm.globals[update.resp_status], DC_RESP_WAITING)
        self.assertIsNone(vm.globals[update.resp_text])

        # 3. Malformed request (short buffer < 20 bytes) -> DC_RESP_MALFORMED.
        vm.globals[update.req_bytes] = b"short"
        vm.globals[update.req_len] = 5
        vm.globals[update.req_seq] = 2
        vm.run(ops, update.function.regs)
        self.assertEqual(vm.globals[update.started_seq], 2)
        self.assertEqual(vm.globals[update.resp_seq], 2)
        self.assertEqual(vm.globals[update.resp_status], DC_RESP_MALFORMED)
        self.assertIsNone(vm.globals[update.resp_text])

        # 4. In-run money increase -> calls native Hero.addMoney (fn 1976), NOT bare field write!
        profile_obj = {"id": "p1"}
        game_data = {0: 1000, 1: 7}  # money=1000, curRunId=7
        vm.game_data = game_data
        hero_obj = {
            0: 37, 1: 100, 2: 0.0, 3: {0: 0},
            4: {0: {0: "PrisonStart"}},  # _level -> map
            5: {},  # inventory
        }
        vm.globals[429] = {0: {0: hero_obj, 1: game_data, 2: {0: profile_obj}}}
        vm.globals[update.health_lock] = True
        pkt_add = REQUEST_HEADER.pack(1, 1, 54321, 7, 0)
        vm.globals[update.req_bytes] = pkt_add
        vm.globals[update.req_len] = len(pkt_add)
        vm.globals[update.req_seq] = 3
        vm.run(ops, update.function.regs)
        self.assertEqual(vm.globals[update.started_seq], 3)
        self.assertEqual(vm.globals[update.resp_seq], 3)
        self.assertEqual(vm.globals[update.resp_status], DC_RESP_READY)
        self.assertEqual(vm.globals[update.resp_text], {0: "ok-receipt", 1: len("ok-receipt")})
        self.assertEqual(game_data[0], 54321)
        self.assertIn(1976, [fid for fid, _ in vm.calls])
        self.assertNotIn(1991, [fid for fid, _ in vm.calls])
        self.assertEqual(hero_obj[0], 37)
        self.assertEqual(vm.globals[update.profile_generation], 3)

        # 5. Reconnect with reset packet.sequence = 1 and money decrease -> calls Hero.removeMoney (1977).
        vm.calls.clear()
        pkt_sub = REQUEST_HEADER.pack(1, 1, 17277, 7, 0)
        vm.globals[update.req_bytes] = pkt_sub
        vm.globals[update.req_len] = len(pkt_sub)
        vm.globals[update.req_seq] = 4
        vm.run(ops, update.function.regs)
        self.assertEqual(vm.globals[update.resp_seq], 4)
        self.assertEqual(vm.globals[update.resp_status], DC_RESP_READY)
        self.assertEqual(game_data[0], 17277)
        self.assertIn(1977, [fid for fid, _ in vm.calls])

        # 6. Hard Rule 2 (at-most-once / never replay on mid-request exception):
        # Simulate an exception inside Hero.addMoney (fn 1976) on seq 5.
        vm.calls.clear()
        vm.raise_on_call = 1976
        pkt_fail = REQUEST_HEADER.pack(2, 1, 99999, 7, 0)
        vm.globals[update.req_bytes] = pkt_fail
        vm.globals[update.req_len] = len(pkt_fail)
        vm.globals[update.req_seq] = 5
        with self.assertRaises(RuntimeError):
            vm.run(ops, update.function.regs)
        # startedSequence == 5 while responseSequence stays 4 -> C fences UNKNOWN!
        self.assertEqual(vm.globals[update.started_seq], 5)
        self.assertEqual(vm.globals[update.resp_seq], 4)

        # Next frame: Boot.update MUST NOT replay seq 5!
        vm.calls.clear()
        vm.raise_on_call = None
        vm.run(ops, update.function.regs)
        self.assertEqual(vm.calls, [])
        self.assertEqual(vm.globals[update.started_seq], 5)
        self.assertEqual(vm.globals[update.resp_seq], 4)
        self.assertEqual(profile_gen, profile_gen)  # referenced register sanity

    def test_optional_real_hlboot_jit_smoke(self):
        hlboot = os.environ.get("MGT_DEADCELLS_HLBOOT")
        hl_src = os.environ.get("MGT_HASHLINK110_SRC")
        if not hlboot or not hl_src:
            self.skipTest("Set MGT_DEADCELLS_HLBOOT and MGT_HASHLINK110_SRC to run real hlboot.dat HL 1.10 JIT smoke.")
        from validate_direct_overlay_jit import validate_hlboot

        result = validate_hlboot(Path(hlboot), allow_download=False)
        self.assertTrue(result["jit"]["ok"])
        self.assertTrue(result["jit"]["stockVerified"])
        self.assertEqual(result["jit"]["compiledCount"], result["overlay"]["patchedCount"])

    def test_hotpatch_cache_mailbox_headers(self):
        from unittest.mock import patch
        import validate_direct_overlay_jit as jit

        with tempfile.TemporaryDirectory() as tmp:
            cache = Path(tmp)
            headers = cache / "Native/CommandMailbox"
            headers.mkdir(parents=True)
            for name in ("MailboxConsumer.h", "MailboxProtocol.h", "MailboxExports.h", "MailboxRendezvousProtocol.h"):
                (headers / name).touch()
            with patch.object(jit, "REPO_ROOT", cache), patch.object(jit, "build_hotpatch_fixture") as build:
                binary = jit.ensure_hotpatch_fixture(cache, cache, synthetic=True)
                binary.touch()
                for name in ("MailboxExports.h", "MailboxRendezvousProtocol.h"):
                    build.reset_mock()
                    jit.ensure_hotpatch_fixture(cache, cache, synthetic=True)
                    build.assert_not_called()
                    newer = binary.stat().st_mtime + 2
                    os.utime(headers / name, (newer, newer))
                    jit.ensure_hotpatch_fixture(cache, cache, synthetic=True)
                    build.assert_called_once()
                    os.utime(binary, (newer, newer))

    def test_real_hl_synthetic_hotpatch_fixture(self):
        """Drive production CommandMailbox.c against real HashLink 1.10 JIT."""
        if platform.system() not in ("Darwin", "Linux"):
            self.skipTest("Real HashLink JIT fixture runs on macOS or Linux x86_64")
        if platform.system() == "Linux" and platform.machine() != "x86_64":
            self.skipTest("Real HashLink JIT fixture needs x86_64 on Linux")
        from validate_direct_overlay_jit import ensure_hotpatch_fixture, resolve_hashlink_110_source, run_hotpatch_fixture

        cache = Path(tempfile.gettempdir()) / "mgt-hl110-cache"
        try:
            hl_src = resolve_hashlink_110_source(cache, allow_download=True)
        except Exception as exc:  # offline environment without cached HashLink 1.10 sources
            self.skipTest(f"HashLink 1.10 source unavailable: {exc}")
        binary = ensure_hotpatch_fixture(hl_src, cache, synthetic=True)
        stock_raw, overlay_raw = _make_hotpatch_bytecode()
        bad = Bytecode.from_bytes(overlay_raw)
        bad.global_types[0] = tIndex(2)  # retype the stock global: parity must refuse it
        with tempfile.TemporaryDirectory(prefix="mgt-dc-synth-hl-") as tmp:
            stock_path = Path(tmp) / "stock.dat"
            overlay_path = Path(tmp) / "overlay.hl"
            bad_path = Path(tmp) / "bad-overlay.hl"
            stock_path.write_bytes(stock_raw)
            overlay_path.write_bytes(overlay_raw)
            bad_path.write_bytes(bad.serialise())
            result = run_hotpatch_fixture(binary, stock_path, overlay_path, 2, 2, bad_overlay=bad_path)
        self.assertTrue(result["ok"])
        self.assertTrue(result["badOverlayRefused"])
        self.assertEqual(result["patchedCount"], 2)
        self.assertEqual(result["roots"], 2)
        self.assertGreaterEqual(result["compareTypes"], 1)
        self.assertGreater(result["flushProtos"], 0)
        self.assertGreaterEqual(result["unprotoType"], 0)
        self.assertTrue(result["sawNullC2hl"])
        self.assertTrue(result.get("executedBoot"))
        self.assertTrue(result.get("sharedClassTables"))
        if platform.system() == "Darwin":
            self.assertTrue(result["realTrampolines"])

    def test_optional_real_hl_hotpatch_fixture(self):
        hlboot = os.environ.get("MGT_DEADCELLS_HLBOOT")
        hl_src = os.environ.get("MGT_HASHLINK110_SRC")
        if not hlboot or not hl_src:
            self.skipTest("Set MGT_DEADCELLS_HLBOOT and MGT_HASHLINK110_SRC to run real hlboot.dat hot-patch fixture.")
        from validate_direct_overlay_jit import validate_hotpatch

        result = validate_hotpatch(Path(hlboot), allow_download=False)
        hotpatch = result["hotpatch"]
        self.assertTrue(hotpatch["ok"])
        self.assertEqual(hotpatch["patchedCount"], result["overlay"]["patchedCount"])
        self.assertEqual(hotpatch["roots"], result["overlay"]["gcRootGlobals"])
        self.assertGreaterEqual(hotpatch["compareTypes"], 1)
        self.assertGreater(hotpatch["flushProtos"], 0)
        self.assertGreaterEqual(hotpatch["unprotoType"], 0)
        self.assertTrue(hotpatch["sawNullC2hl"])


if __name__ == "__main__":
    unittest.main()
