"""Exercise the emitted extra-gem roll around both stock cash exit paths."""

import unittest
from types import SimpleNamespace

from test_deadcells_blueprint_drop import function, op, value
from extra_gem_drop import install_extra_gem_drop
from opcode_patch import instruction


def patched_gold():
    gold = function(
        677, 49,
        p55=("Call1", dict(dst=16, fun=19002, arg0=0)),
        p58=("Call1", dict(dst=8, fun=19003, arg0=0)),
        p67=("Call1", dict(dst=16, fun=19007, arg0=0)),
        p68=("Sub", dict(dst=7, a=7, b=16)),
        p70=("InstanceClosure", dict(dst=17, fun=32449, obj=3)),
        p622=("JSGte", dict(a=43, b=40, offset=53)),
        p640=("JSGte", dict(a=40, b=44, offset=35)),
        p676=("Ret", dict(ret=8)),
    )
    gems = function(
        267, 43,
        p54=("GetThis", dict(dst=18, field=28)),
        p70=("Field", dict(dst=23, obj=24, field=10)),
        p74=("Field", dict(dst=21, obj=24, field=9)),
        p96=("Field", dict(dst=14, obj=26, field=9)),
        p127=("Call3", dict(dst=29, fun=19000, arg0=0, arg1=22, arg2=28)),
    )
    for start, pool in ((99, (12404, 12405, 12436)), (112, (6491, 6514, 6511))):
        for i, kind in enumerate(pool):
            gems.ops[start + 4*i] = op("GetGlobal", {"dst": 28, "global": kind})
            gems.ops[start + 4*i + 1] = op("Int", dict(dst=14, ptr=(13, 7, 3)[i]))
    code = SimpleNamespace(fn={19010: gold, 19002: gems}.__getitem__, add_i32=value,
                           functions=[gold, gems], global_types=[value(3)])
    assert install_extra_gem_drop(code, op, 0, value) == (0,)
    return [instruction(item) for item in gold.ops]


def run(chance, *, roll=0, ticket=0, group=1, second=1, cash_exit=622, candidates=2):
    def array(items):
        return {0: len(items), 1: items}

    original = [["ordinary"], ["cursed"], ["special"], []] + [[] for _ in range(candidates)]
    loot = [row.copy() for row in original]
    mobs = [{0: {9: array(row), 10: i == 3}} for i, row in enumerate(loot)]
    regs = {0: {4: {9: group}, 5: 387, 28: array(mobs)}}
    draws = []
    ops = patched_gold()
    pc = 70
    for _ in range(300):
        name, p = ops[pc]
        pc += 1
        dst = p.get("dst")
        if name == "InstanceClosure":
            # Every carrier still sees the original stock eligibility and contents.
            assert loot == original
            for i, row in enumerate(loot):
                row.append(("cash", i + 10))
            pc += cash_exit - 71
            regs[40] = regs[43] = regs[44] = 0
        elif name == "Ret":
            return loot, draws
        elif name == "Label":
            continue
        elif name == "Null":
            regs[dst] = None
        elif name == "New":
            regs[dst] = {}
        elif name == "GetGlobal":
            regs[dst] = p["global"] or chance
        elif name == "Int":
            regs[dst] = p["ptr"]
        elif name in ("Incr", "Decr"):
            regs[dst] += 1 if name == "Incr" else -1
        elif name in ("Xor", "And"):
            a, b = regs[p["a"]], regs[p["b"]]
            regs[dst] = a ^ b if name == "Xor" else a & b
        elif name in ("GetThis", "Field"):
            regs[dst] = regs[p.get("obj", 0)][p["field"]]
        elif name == "GetArray":
            regs[dst] = regs[p["array"]][regs[p["index"]]]
        elif name in ("Mov", "ToVirtual"):
            regs[dst] = regs[p["src"]]
        elif name == "Call2" and p["fun"] == 3260:
            regs[p["arg0"]]["seed"] = regs[p["arg1"]]
        elif name == "Call2" and p["fun"] == 3253:
            assert "seed" in regs[p["arg0"]]
            bound = regs[p["arg1"]]
            draws.append(bound)
            regs[dst] = {100: roll, 1: 0, 2: second, 15: ticket}[bound]
        elif name == "Call3" and p["fun"] == 19000:
            regs[p["arg1"]][0][9][1].append(("gem", regs[p["arg2"]]))
        elif name.startswith("J"):
            a, b = regs.get(p.get("a")), regs.get(p.get("b"))
            if ((name == "JNull" and regs[p["reg"]] is None) or (name == "JTrue" and regs[p["cond"]])
                    or (name == "JSGte" and a >= b) or (name == "JSLte" and a <= b)
                    or (name == "JSLt" and a < b) or (name == "JNotEq" and a != b) or name == "JAlways"):
                pc += p["offset"]
        else:
            raise AssertionError((name, p))
    raise AssertionError("Unbounded gem loop")


class ExtraGemTest(unittest.TestCase):
    def test_stock_zero_and_roll_boundary(self):
        stock, draws = run(0)
        self.assertEqual(draws, [])
        self.assertEqual(run(1), (stock, []))
        self.assertEqual(run(51, roll=50), (stock, [100]))
        self.assertEqual(run(51, roll=49)[1], [100, 1, 2, 15])
        self.assertEqual(run(101, candidates=0), (run(0, candidates=0)[0], [100]))

    def test_preserve_all_stock_loot_and_cash_on_both_exits(self):
        for exit_op in (622, 640):
            for second in (0, 1):
                stock, _ = run(0, cash_exit=exit_op)
                stock[-1 - second].append(("gem", 6491))
                actual, draws = run(101, roll=99, second=second, cash_exit=exit_op)
                self.assertEqual(actual, stock)
                self.assertEqual(draws, [100, 1, 2, 15])

    def test_group_specific_native_weights(self):
        for group, (a, b, c) in ((4, (12404, 12405, 12436)), (1, (6491, 6514, 6511))):
            kinds = [run(2, group=group, ticket=i)[0][-2][-1][1] for i in range(15)]
            self.assertEqual(kinds, [a] + [b] * 10 + [c] * 4)


if __name__ == "__main__":
    unittest.main()
