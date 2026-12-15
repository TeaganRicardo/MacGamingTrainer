"""Fixture the exact op sequence that edits a selected ordinary gear instance."""

import ast
import struct
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from equipment_quality import (  # noqa: E402
    GET_UPGRADE_LEVEL, MAX_ORDINARY_QUALITY, QUALITY_UP_AFFIX, emit_quality_change,
)


PROJECT = Path(__file__).resolve().parents[3]
# Wire inputs for the wrapper, stated here rather than imported from the legacy
# runtime: five little-endian int32 header words, then the requested tier.
# The amulet (slot 4) has no quality tiers.
REQUEST_HEADER = struct.Struct("<iiiii")
EQUIPMENT_SLOTS = ("weapon1", "weapon2", "skill1", "skill2", "amulet", "backpack")


class Gear:
    def __init__(self, affixes, *, allowed=True):
        self.affixes = affixes
        self.allowed = allowed
        self.ammo = 2
        self.level = 9
        self.inactiveAffixes = []


class Builder:
    def __init__(self):
        self.instructions = []
        self.regs = []
        self.contradiction = None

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

    literal = constant

    def join_identifiers(self, owner, field, *, excluding):
        result = self.register()
        self.emit("join", dst=result, owner=owner, field=field, excluding=excluding)
        return result

    def refresh_inventory(self, game, hero):
        self.emit("refresh")

    def read_equipment(self, inventory):
        result = self.register()
        self.emit("equipped", dst=result, inventory=inventory)
        return [result]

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
            elif op == "join":
                r[a["dst"]] = ",".join(i for i in getattr(r[a["owner"]], a["field"]) if i != r[a["excluding"]])
            elif op == "refresh":
                if self.contradiction:
                    self.contradiction()
            elif op == "equipped":
                r[a["dst"]] = r[a["inventory"]][0]
            elif op == "call":
                gear, *args = (r[x] for x in a["regs"])
                function = a["function"]
                if function == 313:
                    assert args == [REQUEST_HEADER.size]
                    r[a["dst"]] = gear
                elif function == 472:
                    r[a["dst"]] = gear.level
                elif function == 14:
                    r[a["dst"]] = 0 if gear == args[0] else 1
                elif function == 488:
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
            elif op == "Bool":
                r[a["dst"]] = a["value"]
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
                if op == "JUGte":
                    taken = (x & 0xFFFFFFFF) >= y
                elif op in ("JEq", "JNotEq"):
                    taken = (x == y) == (op == "JEq")
                else:
                    taken = {"JSGt": lambda: x > y, "JSGte": lambda: x >= y, "JSLte": lambda: x <= y}[op]()
                if taken:
                    pc += a["offset"]
        return r[result], writes


def set_quality(gear, target):
    builder = Builder()
    result, attempted = emit_quality_change(builder, builder.register(gear), builder.register(target))
    answer, writes = builder.readback(result)
    assert builder.regs[attempted] == bool(writes)
    return answer, writes


def run_command(gear, tier, *, count=4, slot=0, contradiction=None):
    # Load the production wrapper independently of the optional Crashlink import.
    source = PROJECT / "Modules" / "deadcells" / "tools" / "build_live_boot.py"
    native = next(child for child in ast.parse(source.read_text()).body
                  if isinstance(child, ast.ClassDef) and child.name == "LiveUpdate")
    wrapper = next(node for node in native.body if isinstance(node, ast.FunctionDef) and node.name == "edit_gear_quality")
    local = {
        "REQUEST_HEADER": REQUEST_HEADER, "EQUIPMENT_SLOTS": EQUIPMENT_SLOTS,
        "MAX_ORDINARY_QUALITY": MAX_ORDINARY_QUALITY,
        "QUALITY_UP_AFFIX": QUALITY_UP_AFFIX, "GET_UPGRADE_LEVEL": GET_UPGRADE_LEVEL,
        "emit_quality_change": emit_quality_change,
    }
    exec(compile(ast.Module(body=[wrapper], type_ignores=[]), str(source), "exec"), local)
    builder = Builder()
    slots = [gear]
    if contradiction:
        builder.contradiction = lambda: contradiction(gear, slots)
    item = builder.register(gear)
    outcome = builder.register("blocked")
    local["edit_gear_quality"](
        builder, builder.register(tier), builder.register(REQUEST_HEADER.size + count), None, None,
        builder.register(slots), [(item, builder.register(41))], builder.register(slot), item, outcome,
    )
    return builder.readback(outcome)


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

    def test_receipt_checks_exact_tier_and_unchanged_item_after_refresh(self):
        assert run_command(Gear(["Other"]), 2) == ("ok", ["add", "add"])
        assert run_command(Gear(["QualityUp"]), 1) == ("ok", [])
        assert run_command(Gear([]), 1, count=3) == ("blocked", [])
        assert run_command(Gear([]), 1, slot=4) == ("blocked", [])
        assert run_command(Gear([], allowed=False), 1) == ("blocked", [])
        for contradict in (
            lambda gear, slots: slots.__setitem__(0, Gear(["QualityUp"])),
            lambda gear, slots: gear.affixes.append("Unexpected"),
            lambda gear, slots: gear.inactiveAffixes.append("Unexpected"),
            lambda gear, slots: setattr(gear, "level", 19),
            lambda gear, slots: setattr(gear, "ammo", 0),
            lambda gear, slots: gear.affixes.remove("QualityUp"),
        ):
            assert run_command(Gear([]), 1, contradiction=contradict) == ("outcome_unknown", ["add"])


if __name__ == "__main__":
    unittest.main()
