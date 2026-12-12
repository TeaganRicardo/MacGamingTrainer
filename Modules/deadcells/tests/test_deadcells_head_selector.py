"""Execute the emitted wardrobe branches against stock-selector witnesses."""

import ast
import operator
import sys
import unittest
from pathlib import Path
from types import SimpleNamespace as Record

MODULE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(MODULE.parents[1] / "Backend"))
from games.deadcells.runtime.fields import HEAD, OUTFIT  # noqa: E402


class Builder:
    def __init__(self, menu, hero, user):
        self.instructions = []
        self.registers = []
        self.calls = []
        self.screen = menu
        self.hero = hero
        self.user = user

    def register(self, _kind=None, *, value=None):
        self.registers.append(value)
        return len(self.registers) - 1

    def constant(self, value):
        return self.register(value=value)

    literal = constant

    def emit(self, opcode, **args):
        self.instructions.append((opcode, args))
        return len(self.instructions) - 1

    def jump_to(self, branch, target):
        self.instructions[branch][1]["offset"] = target - branch - 1

    def get(self, parent, field):
        result = self.register()
        self.emit("get", dst=result, parent=parent, field=field)
        return result

    def set(self, parent, field, value):
        self.emit("set", src=value, parent=parent, field=field)

    def as_string(self, register):
        result = self.register()
        self.emit("string", dst=result, src=register)
        return result

    def read_global(self, index, klass):
        value = {
            (298, "ui.$Process"): Record(ALL=_array([self.screen]) if self.screen else _array([])),
            (7906, "ui.sel.$HeadSelector"): "head",
            (6914, "ui.sel.$SkinSelector"): "outfit",
        }[index, klass]
        return self.constant(value)

    def call(self, method, *args):
        result = self.register()
        self.emit("call", dst=result, method=method, registers=args)
        return result

    def run(self, *results):
        registers = self.registers
        pc = 0
        comparisons = {"JEq": operator.eq, "JNotEq": operator.ne, "JSGte": operator.ge}
        while pc < len(self.instructions):
            op, a = self.instructions[pc]
            pc += 1
            if op == "Label":
                continue
            if op == "get":
                registers[a["dst"]] = getattr(registers[a["parent"]], a["field"])
            elif op == "set":
                setattr(registers[a["parent"]], a["field"], registers[a["src"]])
            elif op == "string":
                registers[a["dst"]] = str(registers[a["src"]])
            elif op in ("UnsafeCast", "ToVirtual", "Mov"):
                registers[a["dst"]] = registers[a["src"]]
            elif op == "GetArray":
                registers[a["dst"]] = registers[a["array"]][registers[a["index"]]]
            elif op in ("Incr", "Decr"):
                registers[a["dst"]] += 1 if op == "Incr" else -1
            elif op == "call":
                args = [registers[i] for i in a["registers"]]
                registers[a["dst"]] = self.native_call(a["method"], args)
            elif op == "JAlways":
                pc += a["offset"]
            elif op in ("JNull", "JNotNull"):
                if (registers[a["reg"]] is None) == (op == "JNull"):
                    pc += a["offset"]
            elif op in ("JTrue", "JFalse"):
                if bool(registers[a["cond"]]) == (op == "JTrue"):
                    pc += a["offset"]
            elif comparisons[op](registers[a["a"]], registers[a["b"]]):
                pc += a["offset"]
        return tuple(registers[result] for result in results)

    def native_call(self, method, args):
        if method == 20:
            return "".join(args)
        if method == 6007:
            return args[0].kind == args[1]
        if method == 5546:
            return args[1] in args[0].owned
        screen = args[0]
        assert screen.kind == "head"
        if method == 26378:
            return screen.heads.array[args[1]].locked
        if method == 26379:
            return screen.heads.array[args[1]].incompatible
        assert method == 26388
        self.calls.append((screen.uniqId, screen.userHead))
        screen.destroyed = not screen.stays_open
        self.user.heroHeadSkin = screen.userHead
        if not screen.keeps_old_drawable:
            self.hero.heroHead = object()
        return None


def _array(rows):
    return Record(length=len(rows), array=rows)


def _stock_menu(*, kind="head", generation=31, destroyed=False, keeps_old_drawable=False, stays_open=False):
    return Record(
        kind=kind, uniqId=generation, destroyed=destroyed, closeOnValidate=True, userHead="BaseFlame",
        heads=_array([
            Record(id="BaseFlame", locked=False, incompatible=False),
            Record(id="BobbyFlame", locked=False, incompatible=False),
            Record(id="ConciergeFlame", locked=True, incompatible=False),
            Record(id="CellHead", locked=False, incompatible=True),
        ]),
        keeps_old_drawable=keeps_old_drawable, stays_open=stays_open,
    )


def _install_emitter():
    tree = ast.parse((MODULE / "tools" / "build_live_boot.py").read_text())
    emitter = next(node for node in tree.body if isinstance(node, ast.ClassDef) and node.name == "LiveUpdate")
    for name in ("frontmost_ui", "wardrobe_screen", "observe_wardrobe", "wardrobe"):
        method = next(node for node in emitter.body if isinstance(node, ast.FunctionDef) and node.name == name)
        namespace = {"HEAD": HEAD, "OUTFIT": OUTFIT}
        exec(compile(ast.Module(body=[method], type_ignores=[]), "<wardrobe emitter>", "exec"), namespace)
        setattr(Builder, name, namespace[name])


_install_emitter()


def _exercise(menu, identifier=None, *, generation=31, hero_alive=True, hero_head=True):
    hero = Record(life=10 if hero_alive else 0, destroyed=False, heroHead=object() if hero_head else None)
    user = Record(heroHeadSkin="BaseFlame")
    builder = Builder(menu, hero, user)
    outcome, detail = builder.constant("blocked"), builder.constant("-")
    builder.wardrobe(
        builder.constant(HEAD), builder.constant(int(identifier is not None)), builder.constant(identifier),
        builder.constant(generation), builder.constant(hero), builder.constant(user), outcome, detail, head=True,
    )
    return builder.run(outcome, detail), builder.calls, user.heroHeadSkin


class HeadSelectorTests(unittest.TestCase):
    def test_refresh_witness_attests_only_the_live_frontmost_owned_selector(self):
        def observe(menu, owned=("BaseFlame", "SkinBase"), *, life=10):
            hero = Record(life=life, destroyed=False)
            user = Record(heroSkin="SkinBase", heroHeadSkin="BaseFlame")
            builder = Builder(menu, hero, user)
            result = builder.observe_wardrobe(builder.constant(hero), builder.constant(user),
                                              builder.constant(Record(owned=owned)))
            witness = builder.run(result)[0]
            self.assertEqual(builder.calls, [])
            return witness

        self.assertEqual(observe(_stock_menu(), ("BaseFlame",)), "head,31,SkinBase,BaseFlame")
        self.assertEqual(observe(_stock_menu(kind="outfit", generation=34), ("SkinBase",)),
                         "outfit,34,SkinBase,BaseFlame")
        self.assertEqual(observe(_stock_menu(), ("SkinBase",)), "-")
        self.assertEqual(observe(_stock_menu(), life=0), "-")
        for menu in (None, _stock_menu(destroyed=True), _stock_menu(kind="confirmation"), _stock_menu(generation=0)):
            self.assertEqual(observe(menu), "-")
    def test_read_lists_only_owned_compatible_choices_from_frontmost_live_head_selector(self):
        self.assertEqual(_exercise(_stock_menu()), (("ok", "31,BaseFlame,BaseFlame,BobbyFlame"), [], "BaseFlame"))
        for menu in (None, _stock_menu(kind="confirmation"), _stock_menu(kind="outfit"), _stock_menu(destroyed=True)):
            self.assertEqual(_exercise(menu), (("head_unavailable", "-"), [], "BaseFlame"))

    def test_wear_requires_exact_menu_and_only_accepts_a_changed_compatible_owned_head(self):
        self.assertEqual(_exercise(_stock_menu(), "BobbyFlame"), (("ok", "0,BobbyFlame"), [(31, "BobbyFlame")], "BobbyFlame"))
        self.assertEqual(_exercise(_stock_menu(generation=33), "BobbyFlame")[0], ("stale_scene", "-"))
        for identifier in ("ConciergeFlame", "CellHead", "BaseFlame", "SkinRed"):
            with self.subTest(identifier=identifier):
                outcome, calls, current = _exercise(_stock_menu(), identifier)
                self.assertEqual((outcome[0], calls, current), ("head_unavailable", [], "BaseFlame"))
        for kwargs in ({"hero_alive": False}, {"hero_head": False}):
            outcome, calls, current = _exercise(_stock_menu(), "BobbyFlame", **kwargs)
            self.assertEqual((outcome[0], calls, current), ("head_unavailable", [], "BaseFlame"))

    def test_acknowledgment_requires_native_drawable_replaced_and_menu_disposed(self):
        for menu in (_stock_menu(keeps_old_drawable=True), _stock_menu(stays_open=True)):
            outcome, calls, current = _exercise(menu, "BobbyFlame")
            self.assertEqual((outcome[0], calls, current), ("outcome_unknown", [(31, "BobbyFlame")], "BobbyFlame"))


if __name__ == "__main__":
    unittest.main()
