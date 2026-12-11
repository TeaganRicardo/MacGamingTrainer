"""Execute emitted ammo guards along the stock paid-projectile and volley seams."""

import sys
import unittest
from pathlib import Path
from types import SimpleNamespace

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from ammo_consume import BASE_CONSUME_AMMO, BULLET_SHOOT_FROM_WEAPON, install_ammo_guards  # noqa: E402

DUAL_BOW_SHOOT = 35307
BULLET_BLADE_EXECUTE = 35214
BULLET_BLADE = 15738
DUAL_BOW = 15757
MAGIC_BOW = 15796
INFANTRY_BOW = 15742
SINGLE_RANGED = {15735: 3860, 15831: 3956, 15844: 3969}
CLASSES = {
    BULLET_BLADE: 3863, 15742: 3867, 15757: 3882, 15763: 3888, 15766: 3891, 15778: 3903,
    15793: 3918, 15796: 3921, 15798: 3923, 15811: 3936, 15837: 3962, **SINGLE_RANGED,
}


class Operand:
    def __init__(self, value):
        self.value = value


def opcode(op, args):
    return SimpleNamespace(op=op, df={
        key: Operand([Operand(entry) for entry in value] if isinstance(value, list) else value)
        for key, value in args.items()
    })


def fixture():
    stock = {
        BASE_CONSUME_AMMO: (840, 47, {
            143: ("Field", {"dst": 10, "obj": 9, "field": 6}),
            144: ("Int", {"dst": 24, "ptr": 1}),
            145: ("JSLt", {"a": 24, "b": 10, "offset": 2}),
            146: ("ExampleReturn", {"value": False}),
            148: ("PrepareDebit", {}),
            299: ("JAlways", {"offset": 1}),
            301: ("SetField", {"obj": 9, "field": 6, "src": 28}),
            302: ("ExampleReturn", {"value": True}),
        }),
        BULLET_SHOOT_FROM_WEAPON: (289, 39, {
            284: ("JFalse", {"cond": 32, "offset": 2}),
            285: ("Field", {"dst": 15, "obj": 1, "field": 1}),
            286: ("SetThis", {"field": 150, "src": 15}),
            287: ("CallThis", {"dst": 10, "field": 146, "args": []}),
            288: ("Ret", {"ret": 10}),
        }),
        DUAL_BOW_SHOOT: (747, 90, {
            377: ("Label", {}),
            378: ("JSGte", {"a": 7, "b": 6, "offset": 352}),
            379: ("Call1", {"dst": 31, "fun": 1845, "arg0": 0}),
            380: ("JFalse", {"cond": 31, "offset": 350}),
            411: ("CallN", {"dst": 2, "fun": 4907, "args": [50, 47, 24, 28, 48, 16]}),
            433: ("CallMethod", {"dst": 2, "field": 125, "args": [50, 0, 51, 52, 53]}),
            729: ("Incr", {"dst": 7}),
            730: ("JAlways", {"offset": -354}),
            731: ("ExampleReturn", {"value": True}),
        }),
        BULLET_BLADE_EXECUTE: (984, 110, {
            273: ("ExampleMelee", {}),
            274: ("JFalse", {"cond": 46, "offset": 708}),
            296: ("Label", {}),
            298: ("JSGte", {"a": 6, "b": 18, "offset": 684}),
            299: ("Mov", {"dst": 13, "src": 6}),
            300: ("Incr", {"dst": 6}),
            301: ("Call1", {"dst": 23, "fun": 1845, "arg0": 0}),
            302: ("JTrue", {"cond": 23, "offset": 1}),
            303: ("JAlways", {"offset": 679}),
            596: ("CallN", {"dst": 2, "fun": 4907, "args": [67, 5, 52, 12, 65, 37]}),
            601: ("CallMethod", {"dst": 2, "field": 125, "args": [67, 0, 68, 69, 70]}),
            982: ("JAlways", {"offset": -687}),
            983: ("ExampleReturn", {"value": True}),
        }),
    }
    functions = {}
    for n, (length, registers, seams) in stock.items():
        ops = [opcode(*seams.get(i, ("Nop", {}))) for i in range(length)]
        functions[n] = SimpleNamespace(ops=ops, regs=[Operand(3) for _ in range(registers)],
                                       nops=Operand(length), nregs=Operand(registers), debuginfo=Operand([1] * length))
    globals_ = [Operand(7)] + [Operand(-1) for _ in range(max(CLASSES))]
    for index, kind in CLASSES.items():
        globals_[index] = Operand(kind)
    return SimpleNamespace(fn=functions.__getitem__, functions=list(functions.values()), global_types=globals_)


class Shot:
    def __init__(self, code, bow, *, ammo, slot=0, player=True, stale=False, enabled=True,
                 assist=False, available=True, credit=True):
        self.code = code
        self.ammo = {6: ammo}
        self.arrows = []
        self.melee = 0
        slots = [None, None]
        hero = {155: slots}
        self.weapon = {0: hero if player else {}, 1: self.ammo, "class": bow}
        if slot is not None:
            slots[slot] = {1: self.ammo, "class": bow} if stale else self.weapon
        self.assist = assist
        self.credit = credit
        self.globals = {index: index for index in CLASSES}
        self.globals.update({0: enabled, 429: {5: {18: {30: {11: assist}}, 20: hero} if available else None}})

    def run(self, function, pc, **registers):
        state = {int(k[1:]): value for k, value in registers.items()}
        ops = self.code.fn(function).ops
        for _ in range(3000):
            o = ops[pc]
            a = {
                key: [entry.value for entry in value.value] if isinstance(value.value, list) else value.value
                for key, value in o.df.items()
            }
            op = o.op
            pc += 1
            if op in ("Nop", "Label"):
                pass
            elif op == "ExampleMelee":
                self.melee += 1
            elif op == "ExampleReturn":
                return a["value"]
            elif op == "Ret":
                return state[a["ret"]]
            elif op == "GetGlobal":
                state[a["dst"]] = self.globals[a["global"]]
            elif op == "Field":
                state[a["dst"]] = state[a["obj"]][a["field"]]
            elif op == "SetField":
                state[a["obj"]][a["field"]] = state[a["src"]]
            elif op == "SetThis":
                state[0][a["field"]] = state[a["src"]]
            elif op == "Int":
                assert a["ptr"] == 1
                state[a["dst"]] = 0
            elif op == "Incr":
                state[a["dst"]] += 1
            elif op == "Mov":
                state[a["dst"]] = state[a["src"]]
            elif op == "PrepareDebit":
                state[28] = state[10] - 1
            elif op == "CallThis" and a["field"] == 146:
                state[a["dst"]] = None
            elif op == "Call2":
                left, right = (state[a[key]] for key in ("arg0", "arg1"))
                if a["fun"] == 6007:
                    state[a["dst"]] = left["class"] == right
                else:
                    assert a["fun"] == 4799
                    state[a["dst"]] = next((w for w in left if w is not None and w[1] is right), None)
            elif op == "Call1" and a["fun"] == BASE_CONSUME_AMMO:
                state[a["dst"]] = self.debit()
            elif op == "CallN" and a["fun"] == 4907:
                state[a["args"][0]] = {}
            elif op == "CallMethod" and a["field"] == 125:
                self.link(state[a["args"][0]])
            else:
                if op == "JFalse":
                    branch = not state[a["cond"]]
                elif op == "JTrue":
                    branch = state[a["cond"]]
                elif op == "JNull":
                    branch = state[a["reg"]] is None
                elif op == "JNotEq":
                    branch = state[a["a"]] is not state[a["b"]]
                elif op == "JSLt":
                    branch = state[a["a"]] < state[a["b"]]
                elif op == "JSGte":
                    branch = state[a["a"]] >= state[a["b"]]
                else:
                    assert op == "JAlways", op
                    branch = True
                if branch:
                    pc += a["offset"]
        raise AssertionError("did not reach the stock continuation")

    def debit(self):
        return self.assist or self.run(BASE_CONSUME_AMMO, 143, r0=self.weapon, r9=self.ammo)

    def link(self, arrow):
        self.run(BULLET_SHOOT_FROM_WEAPON, 284, r0=arrow, r1=self.weapon, r32=self.credit)
        self.arrows.append(arrow)

    def shoot(self, requested_arrows):
        if self.weapon["class"] == DUAL_BOW:
            self.run(DUAL_BOW_SHOOT, 377, r0=self.weapon, r6=requested_arrows, r7=0)
        elif self.weapon["class"] == BULLET_BLADE:
            self.run(BULLET_BLADE_EXECUTE, 273, r0=self.weapon, r6=0,
                     r18=requested_arrows, r46=self.assist or self.ammo[6] > 0)
        else:
            # Magic Bow's stock compute-once cap precedes all debits/links.
            for _ in range(requested_arrows if self.assist else min(requested_arrows, self.ammo[6])):
                if self.debit():
                    self.link({})
        return self.ammo[6], [150 in arrow for arrow in self.arrows]


class AmmoGuardTests(unittest.TestCase):
    def setUp(self):
        self.code = fixture()
        self.modified = install_ammo_guards(self.code, opcode, 0)

    def test_volley_preserves_count_without_turning_free_arrows_into_recovery_credit(self):
        for bow in DUAL_BOW, MAGIC_BOW:
            for arrows in (3, 6):
                for ammo, expected in ((0, 0), (1, 1), (3, 3), (9, arrows)):
                    for slot in (0, 1):
                        with self.subTest(bow=bow, arrows=arrows, ammo=ammo, slot=slot):
                            self.assertEqual(Shot(self.code, bow, ammo=ammo, slot=slot).shoot(arrows),
                                             (ammo, [False] * expected))
        self.assertEqual(self.modified, [0, 1, 2, 3])

    def test_enabled_equipped_weapon_only_and_already_paid_projectiles_stay_paid(self):
        for bow in DUAL_BOW, MAGIC_BOW, INFANTRY_BOW, BULLET_BLADE:
            for options in (dict(enabled=False), dict(player=False), dict(slot=None), dict(stale=True),
                            dict(available=False)):
                self.assertEqual(Shot(self.code, bow, ammo=2, **options).shoot(1), (1, [True]))
        paid = Shot(self.code, DUAL_BOW, ammo=5, enabled=False)
        self.assertEqual(paid.shoot(1), (4, [True]))
        paid.globals[0] = True
        self.assertEqual(paid.shoot(1), (4, [True, False]))
        paid.globals[0] = False
        self.assertEqual(paid.shoot(1), (3, [True, False, True]))
        self.assertIs(paid.arrows[0][150], paid.ammo)

    def test_vanilla_assist_ammo_and_stock_non_recovery_branch_are_not_blocked(self):
        for bow in DUAL_BOW, MAGIC_BOW, BULLET_BLADE:
            stock = Shot(self.code, bow, ammo=1, enabled=False, assist=True, credit=False)
            enabled = Shot(self.code, bow, ammo=1, assist=True, credit=False)
            self.assertEqual(stock.shoot(3), (1, [False] * 3))
            self.assertEqual(enabled.shoot(3), (1, [False] * 3))

    def test_hybrid_axe_keeps_melee_and_the_stock_partial_volley(self):
        for ammo, enabled, expected in (
            (0, True, (0, [])),
            (1, True, (1, [False])),
            (2, True, (2, [False, False])),
            (1, False, (0, [True])),
            (9, False, (6, [True, True, True])),
        ):
            with self.subTest(ammo=ammo, enabled=enabled):
                shot = Shot(self.code, BULLET_BLADE, ammo=ammo, enabled=enabled)
                self.assertEqual(shot.shoot(3), expected)
                self.assertEqual(shot.melee, 1)

    def test_single_projectile_with_poison_bleed_or_dynamic_charge(self):
        for weapon in SINGLE_RANGED:
            with self.subTest(weapon=weapon):
                self.assertEqual(Shot(self.code, weapon, ammo=1).shoot(1), (1, [False]))
                self.assertEqual(Shot(self.code, weapon, ammo=1, enabled=False).shoot(1), (0, [True]))
                self.assertEqual(Shot(self.code, weapon, ammo=0).shoot(1), (0, []))

    def test_stock_partial_volley_and_changed_native_slot(self):
        for bow in DUAL_BOW, MAGIC_BOW:
            self.assertEqual(Shot(self.code, bow, ammo=1, enabled=False).shoot(6), (0, [True]))
        original = fixture()
        original.fn(DUAL_BOW_SHOOT).ops[433].df["field"].value = 126
        with self.assertRaisesRegex(ValueError, "volley did not match"):
            install_ammo_guards(original, opcode, 0)

    def test_all_emitted_seams_keep_native_metadata_aligned(self):
        for function in self.code.functions:
            self.assertEqual(len(function.regs), function.nregs.value)
            self.assertEqual(len(function.ops), function.nops.value)
            self.assertEqual(len(function.ops), len(function.debuginfo.value))


if __name__ == "__main__":
    unittest.main()
