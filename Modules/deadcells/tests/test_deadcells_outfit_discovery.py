"""Execute the emitted discovery flow on isolated native-shaped records."""

import sys
import unittest
from pathlib import Path
from types import SimpleNamespace as Node

MODULE = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(MODULE.parents[1] / "Backend"), str(MODULE / "tools")]

from discover_blueprint import discover_blueprint  # noqa: E402
from games.deadcells.runtime.fields import DISCOVERABLE_BLUEPRINTS, DISCOVER_BLUEPRINT  # noqa: E402


class NativeDiscovery:
    def __init__(self, *, group=13, dlc=None, cost=1, carried=False, known=False):
        self.catalog = {"GuillainThief": Node(group=group, dlc=dlc, cellCost=cost, droppable=True)}
        self.base_item = Node(unlocked=True, isNew=False, investedCells=0)
        self.profile = Node(itemProgress={"QuickSword": self.base_item}, cells=7, deliveryCount=3)
        self.hero = Node(carried={"GuillainThief"} if carried else set(), worn="DefaultOutfit")
        self.main = Node(waitToSave=False)
        self.profile.itemProgress.update({"GuillainThief": self.base_item} if known else {})
        self.instructions = []
        self.registers = []
        self.native_writes = []

    def emit(self, instruction, **operands):
        self.instructions.append((instruction, operands))
        return len(self.instructions) - 1

    def jump_to(self, branch, destination):
        self.instructions[branch][1]["offset"] = destination - branch - 1

    def register(self, _kind=None):
        return self.constant(None)

    def constant(self, value):
        self.registers.append(value)
        return len(self.registers) - 1

    literal = constant

    def active_profile(self, _user, _hero):
        return self.constant(self.main), self.constant(True)

    def read_global(self, identifier, _type):
        assert identifier == 658
        return self.constant(Node(item=Node(byId=self.catalog)))

    def get(self, owner, field):
        result = self.register()
        self.emit("Field", dst=result, obj=owner, field=field)
        return result

    def set(self, owner, field, value):
        self.emit("SetField", obj=owner, field=field, src=value)

    def call(self, function, *arguments):
        result = self.register()
        self.emit("Call", dst=result, function=function, args=arguments)
        return result

    def execute_native(self, function, *args):
        if function in (625, 627):
            return False
        if function == 295:
            return args[0].get(args[1])
        if function in (5546, 5556):
            progress = args[0].itemProgress.get(args[1])
            return progress is not None if function == 5556 else progress is not None and progress.unlocked
        if function == 2001:
            return args[1] in args[0].carried
        if function == 5544:
            profile, identifier, new = args
            assert identifier not in profile.itemProgress
            self.native_writes.append((function, identifier))
            profile.itemProgress[identifier] = Node(unlocked=False, isNew=new, investedCells=0)
            return True
        if function == 5545:
            return args[0].itemProgress[args[1]]
        if function == 20:
            return args[0] + args[1]
        raise AssertionError(f"Unexpected native call: {function}")

    def execute(self, ordinal, expected_profile=7, operation=DISCOVER_BLUEPRINT):
        self.instructions = []
        self.registers = []
        c = self.constant
        outcome, detail = c("blocked"), c("-")
        discover_blueprint(self, c(operation), c(ordinal), c(expected_profile), c(7), c(None),
                           c(None), c(self.profile), c(self.hero), outcome, detail)
        regs = self.registers
        pc = 0
        while pc < len(self.instructions):
            instruction, op = self.instructions[pc]
            pc += 1
            if instruction == "Field":
                owner, field = regs[op["obj"]], op["field"]
                regs[op["dst"]] = len(owner) if field == "length" else getattr(owner, field)
            elif instruction == "SetField":
                setattr(regs[op["obj"]], op["field"], regs[op["src"]])
            elif instruction in ("Mov", "ToVirtual"):
                regs[op["dst"]] = regs[op["src"]]
            elif instruction == "Bool":
                regs[op["dst"]] = op["value"]
            elif instruction == "Incr":
                regs[op["dst"]] += 1
            elif instruction == "Call":
                regs[op["dst"]] = self.execute_native(op["function"], *(regs[arg] for arg in op["args"]))
            elif instruction in {"JAlways", "JEq", "JNotEq", "JSLt", "JSGte", "JTrue", "JFalse", "JNull", "JNotNull"}:
                a, b = regs[op.get("a", 0)], regs[op.get("b", 0)]
                if (
                    instruction == "JAlways"
                    or instruction == "JEq" and a == b
                    or instruction == "JNotEq" and a != b
                    or instruction == "JSLt" and a < b
                    or instruction == "JSGte" and a >= b
                    or instruction == "JTrue" and regs[op["cond"]]
                    or instruction == "JFalse" and not regs[op["cond"]]
                    or instruction == "JNull" and regs[op["reg"]] is None
                    or instruction == "JNotNull" and regs[op["reg"]] is not None
                ):
                    pc += op["offset"]
            else:
                raise AssertionError(instruction)
        return regs[outcome], regs[detail]


class OutfitDiscoveryTests(unittest.TestCase):
    def test_status_lists_blueprints_without_acting_on_a_retired_command(self):
        vm = NativeDiscovery()
        ordinal = DISCOVERABLE_BLUEPRINTS.index("GuillainThief")
        self.assertEqual(vm.execute(ordinal, expected_profile=0, operation=0), ("blocked", "-,GuillainThief"))
        self.assertEqual(vm.native_writes, [])
        self.assertFalse(vm.main.waitToSave)

    def test_selected_body_blueprint_adds_one_unpurchased_native_record(self):
        vm = NativeDiscovery()
        self.assertEqual(vm.execute(-1), ("ok", "-,GuillainThief"))
        self.assertEqual(vm.native_writes, [])
        self.assertFalse(vm.main.waitToSave)
        ordinal = DISCOVERABLE_BLUEPRINTS.index("GuillainThief")
        self.assertEqual(vm.execute(ordinal), ("ok", "GuillainThief"))
        self.assertEqual(vm.profile.itemProgress["GuillainThief"], Node(unlocked=False, isNew=True, investedCells=0))
        self.assertIs(vm.profile.itemProgress["QuickSword"], vm.base_item)
        self.assertEqual((vm.profile.cells, vm.profile.deliveryCount, vm.hero.worn), (7, 3, "DefaultOutfit"))
        self.assertTrue(vm.main.waitToSave)
        self.assertEqual(vm.execute(ordinal), ("blocked", "-"))
        self.assertEqual(vm.native_writes, [(5544, "GuillainThief")])

    def test_native_outfit_scope_rejects_other_class_owned_carried_and_stale_profile(self):
        ordinal = DISCOVERABLE_BLUEPRINTS.index("GuillainThief")
        for case, options in {
            "weapon": {"group": 4}, "head": {"group": 14}, "dlc": {"dlc": "Paid"},
            "free": {"cost": 0}, "held": {"carried": True}, "owned": {"known": True},
        }.items():
            with self.subTest(case=case):
                vm = NativeDiscovery(**options)
                self.assertEqual(vm.execute(ordinal), ("blocked", "-"))
                self.assertFalse(vm.main.waitToSave)
                self.assertEqual(vm.native_writes, [])
        vm = NativeDiscovery()
        self.assertEqual(vm.execute(ordinal, expected_profile=8), ("stale_profile", "-"))
        self.assertEqual(vm.native_writes, [])


if __name__ == "__main__":
    unittest.main()
