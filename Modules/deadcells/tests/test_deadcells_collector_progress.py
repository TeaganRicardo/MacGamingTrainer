"""Execute the inserted native Collector gates against isolated stock-shaped rows."""

import sys
import unittest
from pathlib import Path
from types import ModuleType, SimpleNamespace
from unittest.mock import patch

from test_deadcells_blueprint_drop import function, op, value

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
crashlink = ModuleType("crashlink.core")
crashlink.tIndex = value
with patch.dict(sys.modules, {"crashlink.core": crashlink}):
    from cell_investments import install_cell_investment_guards


SUPPORTED = (
    (14745, "ui.CollectorPanel.canInvest"),
    (14754, "ui.CollectorPanel.tryInvest"),
    (14700, "ui.ForgeLegendary.onTryToInvest"),
    (5570, "tool.ItemMetaManager.investOnItemProgress"),
)


class NativeCells:
    def __init__(self):
        self.funcs = {
            14745: function(
                24, 11, p18=("JSGte", {"a": 10, "b": 8, "offset": 3}),
                p19=("Field", {"dst": 2, "obj": 1, "field": 3}),
                p20=("Not", {"dst": 2, "src": 2}), p21=("Ret", {"ret": 2}),
                p22=("Bool", {"dst": 2, "value": False}), p23=("Ret", {"ret": 2}),
            ),
            14754: function(
                327, 69, p69=("Call3", {"dst": 1, "fun": 1983, "arg0": 21, "arg1": 2, "arg2": 22}),
                p70=("Ret", {"ret": 1}),
            ),
            14700: function(
                440, 24, p7=("JSLt", {"a": 7, "b": 3, "offset": 2}),
                p36=("Call3", {"dst": 2, "fun": 1983, "arg0": 4, "arg1": 3, "arg2": 15}),
            ),
            5570: function(
                31, 12, p20=("JSLt", {"a": 4, "b": 5, "offset": 8}),
                p21=("Int", {"dst": 4, "ptr": 1}),
                p22=("SetField", {"obj": 2, "field": 1, "src": 4}),
                p23=("Field", {"dst": 6, "obj": 2, "field": 3}),
                p24=("JTrue", {"cond": 6, "offset": 2}),
                p25=("Bool", {"dst": 6, "value": True}),
                p26=("SetField", {"obj": 2, "field": 3, "src": 6}),
                p27=("Bool", {"dst": 6, "value": True}), p28=("Ret", {"ret": 6}),
                p29=("Bool", {"dst": 6, "value": False}), p30=("Ret", {"ret": 6}),
            ),
        }
        self.by_identity = {id(self.funcs[key]): name for key, name in SUPPORTED}
        self.globals = {0: False, 1: None}
        self.debits = []
        install_cell_investment_guards(self, op, 0, 1)

    def fn(self, key):
        return self.funcs[key]

    def full_func_name(self, func):
        return self.by_identity[id(func)]

    def run(self, key, start, regs):
        instructions = self.funcs[key].ops
        index = start
        while index < len(instructions):
            current = instructions[index]
            code = current.op
            args = {name: operand.value for name, operand in current.df.items()}
            index += 1
            if code == "GetGlobal":
                regs[args["dst"]] = self.globals[args["global"]]
            elif code == "JEq":
                if regs[args["a"]] is regs[args["b"]]:
                    index += args["offset"]
            elif code == "JTrue":
                if regs[args["cond"]]:
                    index += args["offset"]
            elif code in ("JSLt", "JSGte"):
                less = regs[args["a"]] < regs[args["b"]]
                if less == (code == "JSLt"):
                    index += args["offset"]
            elif code == "Field":
                regs[args["dst"]] = regs[args["obj"]].fields[args["field"]]
            elif code == "SetField":
                regs[args["obj"]].fields[args["field"]] = regs[args["src"]]
            elif code == "Not":
                regs[args["dst"]] = not regs[args["src"]]
            elif code in ("Int", "Bool"):
                regs[args["dst"]] = 0 if code == "Int" else args["value"]
            elif code == "Call3":
                if args["fun"] != 1983:
                    raise AssertionError(args)
                self.debits.append(regs[args["arg1"]])
            elif code == "Ret":
                return regs.get(args["ret"])
            else:
                raise AssertionError((key, code))


class CollectorCompletionTests(unittest.TestCase):
    def test_only_the_scoped_existing_row_can_skip_to_the_stock_purchase(self):
        vm = NativeCells()
        selected = SimpleNamespace(fields={1: 4, 3: False})
        duplicate = SimpleNamespace(fields={1: 4, 3: False})
        def can_buy(row):
            return vm.run(14745, 18, {1: row, 8: 0, 10: 0})

        def commit(row, invested=4):
            row.fields[1] = invested
            return vm.run(5570, 20, {2: row, 4: invested, 5: 20})

        self.assertFalse(can_buy(selected))
        vm.globals[1] = selected
        self.assertTrue(can_buy(selected))
        self.assertFalse(can_buy(duplicate))
        self.assertFalse(commit(duplicate))
        self.assertEqual(duplicate.fields, {1: 4, 3: False})
        self.assertTrue(commit(selected))
        self.assertEqual(selected.fields, {1: 0, 3: True})
        self.assertFalse(can_buy(selected))

        vm.run(14754, 69, {1: None, 2: 1, 13: selected})
        self.assertEqual(vm.debits, [])
        vm.run(14754, 69, {1: None, 2: 1, 13: duplicate})
        self.assertEqual(vm.debits, [1])

        vm.globals[1] = None
        self.assertTrue(commit(duplicate, 20))  # Natural stock completion is unchanged.

    def test_infinite_cells_waives_cost_without_completing_investment(self):
        vm = NativeCells()
        blade = SimpleNamespace(fields={1: 4, 3: False})
        vm.globals[0] = True
        self.assertTrue(vm.run(14745, 18, {1: blade, 8: 0, 10: 0}))
        vm.run(14754, 69, {1: None, 2: 1, 13: blade})
        self.assertEqual(vm.debits, [])
        self.assertFalse(vm.run(5570, 20, {2: blade, 4: 4, 5: 20}))
        self.assertEqual(blade.fields, {1: 4, 3: False})


if __name__ == "__main__":
    unittest.main()
