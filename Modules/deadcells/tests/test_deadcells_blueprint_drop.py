"""Exercise the emitted blueprint branches on an isolated native-shape fixture."""

import sys
import unittest
from types import SimpleNamespace
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from blueprint_drop import install_blueprint_drop  # noqa: E402


class Value:
    def __init__(self, n):
        self.value = n


value = Value


def op(name, fields):
    return SimpleNamespace(op=name, df={
        k: value([x if hasattr(x, "value") else value(x) for x in v] if isinstance(v, list) else v) for k, v in fields.items()
    })


def function(length, size, **patches):
    ops = [op("Label", {}) for _ in range(length)]
    for index, (instruction, fields) in patches.items():
        ops[int(index[1:])] = op(instruction, fields)
    return SimpleNamespace(ops=ops, regs=[value(0)] * size, debuginfo=value([None] * length),
                           nops=value(length), nregs=value(size), assigns=[])


class Code:
    def __init__(self):
        lottery = ("Call3", dict(dst=5, fun=18967, arg0=0, arg1=8, arg2=68))
        self.funcs = {
            18965: function(
                1560, 79,
                p634=("StaticClosure", dict(dst=68, fun=32430)), p635=lottery,
                p636=("StaticClosure", dict(dst=68, fun=32431)), p637=lottery,
                p638=("AllocateOtherStockLoot", {}), p639=("Ret", {}),
            ),
            18967: function(
                285, 48,
                p256=("JTrue", dict(cond=10, offset=9)),
                p265=("Call3", dict(dst=44, fun=15603, arg0=3, arg1=45, arg2=46)),
                p268=("Call2", dict(dst=12, fun=15607, arg0=3, arg1=4)),
                p269=("ToVirtual", dict(dst=45, src=12)),
                p270=("JNull", dict(reg=45, offset=13)),
                p275=("Field", dict(dst=15, obj=45, field=1)),
                p276=("CallMethod", dict(dst=12, field=5, args=[1, 15])),
                p280=("StockPickCarrier", {}),
                p283=("Call3", dict(dst=8, fun=18968, arg0=0, arg1=41, arg2=15)),
                p284=("Ret", {}),
            ),
            18968: function(
                26, 15,
                p15=("MakeEnum", dict(dst=14, construct=4, args=[2])),
                p16=("Call2", dict(dst=11, fun=52, arg0=12, arg1=14)),
                p17=("JAlways", dict(offset=7)),
                p23=("MakeEnum", dict(dst=14, construct=4, args=[2])),
                p24=("Call2", dict(dst=11, fun=52, arg0=12, arg1=14)),
                p25=("Ret", {}),
            ),
            19029: function(
                242, 37,
                p239=("JTrue", dict(cond=9, offset=1)),
                p240=("Call1", dict(dst=16, fun=18970, arg0=0)),
                p241=("Ret", dict(ret=16)),
            ),
        }
        self.functions = list(self.funcs.values())
        self.global_types = [value(3)]

    def fn(self, identity):
        return self.funcs[identity]

    @staticmethod
    def add_i32(n):
        return value(n)


class Engine:
    def __init__(self, *, patched=True):
        self.code = Code()
        self.globals = {0: 0}
        if patched:
            assert install_blueprint_drop(self.code, op, 0, value) == [0, 1, 2, 3]
        self.trace = []
        self.overlay_draws = 0
        self.global_writes = 0

    def biome(self, *, winner=False, guaranteed=False, weight=8, gate=12, flawless=False,
              abort=False, bypass=False, vanilla_duplicate=False):
        mob = {9: [], 15: []}
        item = "RareBow"
        list_kind = 15 if flawless else 9
        if vanilla_duplicate:
            mob[list_kind].append(SimpleNamespace(item=item))
        chance = dict(kind="archer", item=item)
        level = SimpleNamespace(seed=173, mob=mob, item=item, chance=chance, winner=winner, weight=weight,
                                gate=gate, list_kind=list_kind, guaranteed=guaranteed, abort=abort)
        self.run(19029, 239, {0: level, 9: bypass})
        return mob

    def call(self, function, *argv):
        if function == 18970:
            level, = argv
            assert self.run(18965, 634, {0: level, 8: {"archer": [level.mob]}}) is None
            self.trace.append("shops")
            if level.abort:
                raise RuntimeError("aborted generation")
        elif function == 18967:
            level, mobs, lottery = argv
            if lottery == 32430:
                self.trace.append("outfits")
                return None
            self.run(18967, 256, {0: level, 1: mobs, 3: [level.weight, level], 4: None,
                                  10: level.guaranteed, 45: None, 46: None})
        elif function == 15603:
            lottery, *_ = argv
            lottery[0] += 100
        elif function == 15607:
            lottery, callback = argv
            total, level = lottery
            if callback is None:
                self.trace.append(("stock-lottery", total))
                return level.chance if (level.winner or level.guaranteed) else None
            assert total == level.weight
            assert 0 <= callback(total) < total
            return level.chance
        elif function == 3260:
            rng, _ = argv
            rng["calls"] = 0
        elif function == 3253:
            rng, bound = argv
            rng["calls"] += 1
            self.overlay_draws += 1
            return min(self.level.gate, bound - 1) if rng["calls"] == 1 else 0
        elif function == 3255:
            _, carriers = argv
            return carriers[0]
        elif function == 18968:
            level, carrier, item = argv
            self.run(18968, 15 if level.list_kind == 15 else self.normal_push,
                     {0: level, 12: carrier[level.list_kind], 2: item})
        elif function == 52:
            collection, drop = argv
            collection.append(drop)
            return len(collection)
        elif function == 61:
            collection, drop = argv
            index = next(i for i, item in enumerate(collection) if item is drop)
            collection.pop(index)
            return True
        else:
            raise AssertionError(function)

    @property
    def normal_push(self):
        return max(i for i, o in enumerate(self.code.fn(18968).ops) if o.op == "MakeEnum")

    def run(self, identity, pc, r):
        ops = self.code.fn(identity).ops
        previous = getattr(self, "level", None)
        self.level = r[0]
        try:
            while pc < len(ops):
                instruction = ops[pc]
                name = instruction.op
                a = {k: v.value for k, v in instruction.df.items()}
                pc += 1
                d = a.get("dst")
                if name == "Label":
                    continue
                if name == "Ret":
                    return None
                if name in ("JAlways", "JEq", "JNotEq", "JNull", "JNotNull", "JTrue", "JFalse", "JSLt", "JSGte"):
                    if (name == "JAlways"
                        or (name == "JEq" and r[a["a"]] == r[a["b"]])
                        or (name == "JNotEq" and r[a["a"]] != r[a["b"]])
                        or (name == "JNull" and r[a["reg"]] is None)
                        or (name == "JNotNull" and r[a["reg"]] is not None)
                        or (name == "JTrue" and r[a["cond"]])
                        or (name == "JFalse" and not r[a["cond"]])
                        or (name == "JSLt" and r[a["a"]] < r[a["b"]])
                        or (name == "JSGte" and r[a["a"]] >= r[a["b"]])):
                        pc += a["offset"]
                elif name in ("Int", "Bool", "StaticClosure"):
                    r[d] = a.get("ptr", a.get("value", a.get("fun")))
                elif name == "Null":
                    r[d] = None
                elif name == "GetGlobal":
                    r[d] = self.globals.get(a["global"], 0 if self.code.global_types[a["global"]].value in (3, 7) else None)
                elif name == "SetGlobal":
                    self.globals[a["global"]] = r[a["src"]]
                    self.global_writes += 1
                elif name == "GetThis":
                    assert a["field"] == 5
                    r[d] = self.level.seed
                elif name == "Field":
                    field = a["field"]
                    obj = r[a["obj"]]
                    r[d] = (obj["item" if field == 0 else "kind"] if isinstance(obj, dict) else obj[field])
                elif name == "SetField":
                    r[a["obj"]][a["field"]] = r[a["src"]]
                elif name == "New":
                    r[d] = {}
                elif name == "Xor":
                    r[d] = r[a["a"]] ^ r[a["b"]]
                elif name == "And":
                    r[d] = r[a["a"]] & r[a["b"]]
                elif name == "Decr":
                    r[d] -= 1
                elif name in ("SafeCast", "ToVirtual"):
                    r[d] = r[a["src"]]
                elif name == "CallMethod":
                    owner, key = (r[x.value] for x in a["args"])
                    r[d] = owner[key]
                elif name == "InstanceClosure":
                    rng = r[a["obj"]]
                    r[d] = lambda bound: self.call(3253, rng, bound)
                elif name.startswith("Call"):
                    r[d] = self.call(a["fun"], *(r[a["arg" + str(i)]] for i in range(int(name[-1]))))
                elif name == "StockPickCarrier":
                    r[41] = self.level.mob
                    r[15] = self.level.item
                elif name == "MakeEnum":
                    r[d] = SimpleNamespace(item=r[a["args"][0].value])
                elif name == "AllocateOtherStockLoot":
                    self.trace.append(("gear-cells-carrier", not bool(self.level.mob[9])))
                else:
                    raise AssertionError(name)
        finally:
            self.level = previous


class BlueprintDropTests(unittest.TestCase):
    def test_stock_is_exact_no_op_and_skip_constructor_never_reads_pending(self):
        for winner in (False, True):
            before, after = Engine(patched=False), Engine()
            self.assertEqual(before.biome(winner=winner), after.biome(winner=winner))
            self.assertEqual(before.trace, after.trace)
            self.assertEqual(after.overlay_draws, 0)
            self.assertEqual(after.global_writes, 0)
        self.assertEqual(Engine().biome(bypass=True), {9: [], 15: []})

    def test_zero_removes_exact_optional_instance_after_stock_allocation(self):
        engine = Engine()
        engine.globals[0] = 1
        for flawless in (False, True):
            actual = engine.biome(winner=True, flawless=flawless, vanilla_duplicate=True)
            self.assertEqual(len(actual[15 if flawless else 9]), 1)
        self.assertEqual(engine.trace,
                         ["outfits", ("stock-lottery", 108), ("gear-cells-carrier", False), "shops",
                          "outfits", ("stock-lottery", 108), ("gear-cells-carrier", True), "shops"])

    def test_100_adds_one_after_a_stock_miss_and_preserves_original_carrier(self):
        engine = Engine()
        engine.globals[0] = 101
        self.assertEqual(len(engine.biome()[9]), 1)
        self.assertEqual(engine.trace[-2:], [("gear-cells-carrier", True), "shops"])
        self.assertEqual(len(engine.biome(winner=True)[9]), 1)
        self.assertEqual(engine.trace[-2:], [("gear-cells-carrier", False), "shops"])
        self.assertEqual(engine.biome(weight=0)[9], [])

    def test_absolute_threshold_and_native_guarantees(self):
        engine = Engine()
        engine.globals[0] = 21
        self.assertEqual([len(engine.biome(gate=gate)[9]) for gate in (0, 19, 20, 99)], [1, 1, 0, 0])
        engine.globals[0] = 1
        draws = engine.overlay_draws
        self.assertEqual(len(engine.biome(guaranteed=True)[9]), 1)
        self.assertEqual(engine.overlay_draws, draws)

    def test_aborted_biome_cannot_leak_into_next_constructor(self):
        engine = Engine()
        engine.globals[0] = 101
        with self.assertRaisesRegex(RuntimeError, "aborted"):
            engine.biome(abort=True)
        writes = engine.global_writes
        engine.globals[0] = 0
        self.assertEqual(engine.biome()[9], [])
        self.assertEqual(engine.global_writes, writes)
        engine.globals[0] = 101
        self.assertEqual(engine.biome(weight=0)[9], [])


if __name__ == "__main__":
    unittest.main()
