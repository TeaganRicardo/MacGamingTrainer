"""Exercise both generation rolls in the same function, after the blueprint edit."""

import unittest

from test_deadcells_blueprint_drop import Engine, op, value
from equipment_drop import install_equipment_drop
from food_drop import install_food_drop
from opcode_patch import instruction


def patched_rolls():
    code = Engine().code
    mobs = code.fn(18965)
    code.ints = {i: value(n) for i, n in ((1, 0), (13, 1), (14, 2), (25, 200), (8, 15), (15, 3))}
    code.floats = {76: value(0.05), 5: value(100.)}
    code.global_types.extend([value(3), value(3)])

    mobs.ops[872] = op("SDiv", dict(dst=41, a=41, b=43))
    mobs.ops[873] = op("Float", dict(dst=43, ptr=76))
    mobs.ops[874] = op("JNotLt", dict(a=41, b=43, offset=33))
    mobs.ops[910] = op("Incr", dict(dst=4))
    mobs.ops[967] = op("Call4", dict(dst=65, fun=18978, arg0=0, arg1=37, arg2=38, arg3=70))
    for i, (count, weight) in enumerate(((1, 25), (13, 8), (14, 15))):
        at = 1067 + 5 * i
        mobs.ops[at - 2] = op("Int", dict(dst=4, ptr=count))
        mobs.ops[at] = op("Int", dict(dst=4, ptr=weight))
        mobs.ops[at + 1] = op("ToDyn", dict(dst=28, src=4))
        mobs.ops[at + 2] = op("Call3", dict(dst=77, fun=15603, arg0=74, arg1=27, arg2=28))
    mobs.ops[1082] = op("Call2", dict(dst=15, fun=15607, arg0=74, arg1=75))
    mobs.ops[1086] = op("JSGte", dict(a=4, b=12, offset=220))
    assert install_equipment_drop(code, op, 1) == install_food_drop(code, op, 2) == (0,)
    return code, [instruction(item) for item in mobs.ops]


class MobDropTest(unittest.TestCase):
    def test_stock_and_all_percentages(self):
        code, ops = patched_rolls()
        for percent in range(-1, 101):
            stored = {1: percent + 1, 2: 101 - (percent + 1)}
            r, weights, pc = {}, [], 873
            while True:
                name, args = ops[pc]
                pc += 1
                dst = args.get("dst")
                if name == "GetGlobal":
                    r[dst] = stored[args["global"]]
                elif name == "Float":
                    r[dst] = code.floats[args["ptr"]].value
                elif name == "Int":
                    r[dst] = code.ints.get(args["ptr"], value(args["ptr"])).value
                elif name == "JEq":
                    pc += args["offset"] * (r[args["a"]] == r[args["b"]])
                elif name == "Decr":
                    r[dst] -= 1
                elif name in ("Mov", "ToSFloat", "ToDyn"):
                    r[dst] = r[args["src"]]
                elif name in ("Mul", "Sub", "SDiv"):
                    a, b = r[args["a"]], r[args["b"]]
                    r[dst] = a * b if name == "Mul" else a - b if name == "Sub" else a / b
                elif name == "JNotLt":
                    self.assertEqual(r[args["b"]], 0.05 if percent == 100 else (99 - percent) / 100)
                    pc = next(i for i in range(pc, len(ops)) if ops[i][0] == "GetGlobal" and ops[i][1]["global"] == 1)
                elif name == "Call3":
                    self.assertEqual(args["fun"], 15603)
                    weights.append(r[args["arg2"]])
                elif name == "Call2":
                    self.assertEqual(args["fun"], 15607)
                    break
                elif name != "Label":
                    self.fail(name)
            self.assertEqual(weights, [200, 15, 3] if percent < 0 else [6 * (100 - percent), 5 * percent, percent])


if __name__ == "__main__":
    unittest.main()
