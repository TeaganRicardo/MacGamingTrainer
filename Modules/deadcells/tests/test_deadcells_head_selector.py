"""Execute the emitted wardrobe branches against a disposable in-level hero."""

import operator
import sys
import unittest
from pathlib import Path
from types import SimpleNamespace as Record

MODULE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(MODULE / "tools"))
from live_appearance import appearance  # noqa: E402

# Mailbox operation numbers for the two wardrobe requests, stated here rather
# than imported from the legacy runtime. The emitted branches only compare them.
OUTFIT, HEAD = 141, 145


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

    appearance_sprite, appearance_generation, appearance_head, appearance_outfit, appearance_scene = range(100, 105)

    def read_global(self, index, klass):
        return self.constant(self.globals.get(index))

    def field(self, parent, field):
        assert field == "forcedCustomHead"
        return 0, 367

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
            if op in ("Label", "Trap", "EndTrap"):
                continue
            if op == "get":
                registers[a["dst"]] = getattr(registers[a["parent"]], a["field"])
            elif op == "set":
                setattr(registers[a["parent"]], a["field"], registers[a["src"]])
            elif op == "string":
                registers[a["dst"]] = str(registers[a["src"]])
            elif op == "Null":
                registers[a["dst"]] = None
            elif op == "SetGlobal":
                self.globals[a["global"]] = registers[a["src"]]
            elif op == "CallMethod":
                args = [registers[i] for i in a["args"]]
                if a["field"] == 122:
                    assert args == [self.hero]
                    registers[a["dst"]] = Record()
                else:
                    assert a["field"] == 0
                    head, stage, parent, ui = args
                    assert parent is None and ui is None and head.forcedCustomHead.item
                    head.level, head.hero = stage, self.hero
            elif op in ("SafeCast", "UnsafeCast", "ToVirtual", "Mov"):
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
        self.calls.append(method)
        if method == 2200:
            assert args == [self.hero.heroHead]
        elif method == 1966:
            self.user.heroSkin = args[1]
            if not self.failed_rebuild:
                self.hero.spr = object()
        else:
            raise AssertionError(method)


class WardrobeTests(unittest.TestCase):
    def setUp(self):
        self.hero = Record(spr=object(), kind="beheaded", life=25, destroyed=False,
                           heroHead=Record(forcedCustomHead=None, heroHasHead=True))
        self.stage = Record(uniqId=2)
        self.user = Record(heroSkin="Classic", heroHeadSkin="BaseFlame")
        rows = [Record(item="BaseFlame"), Record(item="BobbyFlame")]
        self.slots = {4258: "beheaded", 658: Record(customHead=Record(all=Record(length=2, array=rows)))}
        self.calls = []

    def request(self, sequence, op=0, identifier=None, expected=0, fail=False):
        b = Builder(None, self.hero, self.user)
        b.globals, b.failed_rebuild = self.slots, fail
        outcome = b.constant("blocked")
        witness = appearance(b, b.constant(self.hero), b.constant(self.stage), b.constant(self.user),
                             b.constant(op), b.constant(identifier), b.constant(expected), b.constant(sequence),
                             outcome, OUTFIT, HEAD, int)
        result = b.run(outcome, witness)
        self.calls.extend(b.calls)
        return result

    def test_changes_are_visual_and_expire_with_native_drawables(self):
        self.assertEqual(self.request(1)[1], "1,Classic,BaseFlame")
        self.assertEqual(self.request(2, OUTFIT, "Red", 1), ("ok", "2,Red,BaseFlame"))
        self.assertEqual(self.request(3, HEAD, "BobbyFlame", 2), ("ok", "3,Red,BobbyFlame"))
        self.assertEqual(self.request(4)[1], "3,Red,BobbyFlame")
        self.assertEqual(self.calls, [1966, 2200])
        self.assertEqual(vars(self.user), {"heroSkin": "Classic", "heroHeadSkin": "BaseFlame"})
        self.hero.spr = object()
        self.assertEqual(self.request(5, OUTFIT, "Other", 3), ("outfit_unavailable", "5,Classic,BobbyFlame"))
        self.stage.uniqId = 3
        self.assertEqual(self.request(6, HEAD, "BaseFlame", 5)[0], "head_unavailable")
        self.assertEqual(self.request(7, HEAD, "UnknownHead", 6)[0], "head_unavailable")
        self.assertEqual(self.calls, [1966, 2200])

    def test_invalid_hero_and_unconfirmed_rebuild(self):
        self.hero.kind = "richter"
        self.assertEqual(self.request(1)[1], "-")
        self.hero.kind = "beheaded"
        self.assertEqual(self.request(2)[1], "2,Classic,BaseFlame")
        self.assertEqual(self.request(3, OUTFIT, "Red", 2, fail=True)[0], "outcome_unknown")
        self.assertEqual(self.user.heroSkin, "Classic")


if __name__ == "__main__":
    unittest.main()
