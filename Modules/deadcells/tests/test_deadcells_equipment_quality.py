"""Fixture the exact op sequence that edits a selected ordinary gear instance."""

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from equipment_quality import emit_quality_change  # noqa: E402


class Gear:
    def __init__(self, affixes, *, allowed=True):
        self.affixes = affixes
        self.allowed = allowed
        self.ammo = 2
        self.level = 9


class Builder:
    def __init__(self):
        self.instructions = []
        self.regs = []

    def register(self, value=None):
        self.regs.append(value)
        return len(self.regs) - 1

    def constant(self, value):
        return self.register(value)

    def emit(self, instruction, **args):
        self.instructions.append((instruction, args))
        return len(self.instructions) - 1

    def jump_to(self, branch, target):
        self.instructions[branch][1]["offset"] = target - branch - 1

    def none(self, function, argument):
        assert (function, argument) == (503, 2)
        return self.register()

    def read_global(self, index, name):
        assert name == "String"
        return self.register({1560: "Legendary", 5080: "QualityUp"}[index])

    def get(self, parent, field):
        result = self.register()
        self.emit("get", dst=result, parent=parent, field=field)
        return result

    def set(self, parent, field, value):
        self.emit("set", src=value, parent=parent, field=field)

    def call(self, function, *args):
        result = self.register()
        self.emit("call", dst=result, function=function, regs=args)
        return result

    def readback(self, result):
        r = self.regs
        pc = 0
        writes = []
        while pc < len(self.instructions):
            op, a = self.instructions[pc]
            pc += 1
            if op == "Label":
                continue
            if op == "get":
                r[a["dst"]] = getattr(r[a["parent"]], a["field"])
            elif op == "set":
                setattr(r[a["parent"]], a["field"], r[a["src"]])
            elif op == "call":
                gear, *args = (r[x] for x in a["regs"])
                function = a["function"]
                if function == 488:
                    r[a["dst"]] = gear.affixes.count("QualityUp")
                elif function == 506:
                    r[a["dst"]] = args[0] in gear.affixes
                elif function == 499:
                    r[a["dst"]] = gear.allowed
                elif function == 503:
                    assert args == ["QualityUp", None]
                    gear.affixes.append(args[0])
                    gear.ammo = 6  # Stock addAffix can refill a loaded weapon.
                    writes.append("add")
                else:
                    assert function == 502 and args == ["QualityUp"]
                    gear.affixes.remove(args[0])
                    writes.append("remove")
            elif op == "Mov":
                r[a["dst"]] = r[a["src"]]
            elif op in ("Incr", "Decr"):
                r[a["dst"]] += 1 if op == "Incr" else -1
            elif op == "JAlways":
                pc += a["offset"]
            elif op in ("JTrue", "JFalse"):
                if bool(r[a["cond"]]) == (op == "JTrue"):
                    pc += a["offset"]
            else:
                x, y = r[a["a"]], r[a["b"]]
                taken = {"JUGte": (x & 0xFFFFFFFF) >= y, "JEq": x == y, "JSGt": x > y,
                         "JSGte": x >= y, "JSLte": x <= y, "JNotEq": x != y}[op]
                if taken:
                    pc += a["offset"]
        return r[result], writes


def set_quality(gear, target):
    builder = Builder()
    result = emit_quality_change(builder, builder.register(gear), builder.register(target))
    return builder.readback(result)


class EquipmentQualityTests(unittest.TestCase):
    def test_apply_and_remove_only_quality_stacks_without_refill_or_level_change(self):
        gear = Gear(["BleedOnHit", "QualityUp", "Colorless"])
        assert set_quality(gear, 3) == (3, ["add", "add"])
        assert set_quality(gear, 3) == (3, [])
        assert set_quality(gear, 0) == (0, ["remove"] * 3)
        assert (gear.affixes, gear.ammo, gear.level) == (["BleedOnHit", "Colorless"], 2, 9)

    def test_legendary_invalid_and_tag_restricted_attempts_leave_gear_unchanged(self):
        for target, gear in (
            (-1, Gear([])), (4, Gear([])), (3, Gear(["Legendary"])), (3, Gear([], allowed=False)),
        ):
            before = (list(gear.affixes), gear.ammo, gear.level)
            assert set_quality(gear, target) == (-1, [])
            assert (gear.affixes, gear.ammo, gear.level) == before
