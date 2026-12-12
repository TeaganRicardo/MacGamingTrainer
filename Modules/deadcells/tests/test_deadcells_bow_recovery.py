"""Exercise both bow recovery paths and the stock continuation."""

import sys
import unittest
from pathlib import Path
from types import SimpleNamespace

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from bow_recovery import OLD_SKILL_EXECUTE, install_bow_recovery  # noqa: E402


RAPID_FIRE_CLASSES = {15723: 3848, 15742: 3867, 15766: 3891, 15793: 3918, 15796: 3921, 15798: 3923}


class Operand:
    def __init__(self, value):
        self.value = value


def opcode(op, args):
    return SimpleNamespace(op=op, df={key: Operand(value) for key, value in args.items()})


def fixture():
    stock = [opcode("Nop", {}) for _ in range(57)]
    stock[19] = opcode("JFalse", {"cond": 4, "offset": 2})
    stock[20] = opcode("Null", {"dst": 6})
    stock[21] = opcode("Call2", {"dst": 3, "fun": 1507, "arg0": 0, "arg1": 6})
    stock[22] = opcode("GetThis", {"dst": 7, "field": 44})
    fn = SimpleNamespace(
        ops=stock, regs=[Operand(3) for _ in range(14)], nops=Operand(57),
        nregs=Operand(14), debuginfo=Operand([1] * 57),
    )
    globals_ = [Operand(7)] + [Operand(-1) for _ in range(max(RAPID_FIRE_CLASSES))]
    for index, kind in RAPID_FIRE_CLASSES.items():
        globals_[index] = Operand(kind)
    return SimpleNamespace(
        fn=lambda index: {OLD_SKILL_EXECUTE: fn}[index], functions=[fn],
        global_types=globals_, floats=[Operand(0.5), Operand(0.0)],
    ), fn


def run_shot(code, fn, *, weapon_class=15793, slot=0, enabled=True, from_player=True,
             stale=False, is_weapon_skill=True, automatic=True, has_game=True, recovery=18.0):
    item = object()
    slots = [None, None]
    hero = {155: slots}
    weapon = {0: hero if from_player else {}, 1: item, "class": weapon_class}
    if slot is not None:
        slots[slot] = {1: item, "class": weapon_class} if stale else weapon
    skill = {21: 9.0, 22: recovery, 44: object(), 51: weapon,
             "class": 158 if is_weapon_skill else 0}
    regs = {0: skill, 4: automatic}
    globals_ = {0: enabled, 158: 158, **{index: index for index in RAPID_FIRE_CLASSES},
                429: {5: {20: hero} if has_game else None}}
    pc = 19
    cooldowns = []
    while True:
        index = pc
        instruction = fn.ops[index]
        pc += 1
        a = {key: value.value for key, value in instruction.df.items()}
        op = instruction.op
        if op == "GetGlobal":
            regs[a["dst"]] = globals_[a["global"]]
        elif op == "SafeCast":
            assert regs[a["src"]]["class"] == 158
            regs[a["dst"]] = regs[a["src"]]
        elif op == "Field":
            regs[a["dst"]] = regs[a["obj"]][a["field"]]
        elif op == "Null":
            regs[a["dst"]] = None
        elif op == "Call2":
            left, right = (regs[a[key]] for key in ("arg0", "arg1"))
            if a["fun"] == 1507:
                assert left is skill and right is None
                skill[21] = skill[22]
                cooldowns.append(index)
            elif a["fun"] == 6007:
                regs[a["dst"]] = left["class"] == right
            elif a["fun"] == 4799:
                regs[a["dst"]] = next((w for w in left if w is not None and w[1] is right), None)
            else:
                raise AssertionError(op)
        elif op == "GetThis":
            if a["field"] == 44:
                return skill[21], skill[22], cooldowns, index
            regs[a["dst"]] = skill[a["field"]]
        elif op == "Float":
            regs[a["dst"]] = code.floats[a["ptr"]].value
        elif op == "Mul":
            regs[a["dst"]] = regs[a["a"]] * regs[a["b"]]
        elif op == "SetThis":
            skill[a["field"]] = regs[a["src"]]
        else:
            if op == "JFalse":
                branch = not regs[a["cond"]]
            elif op == "JTrue":
                branch = regs[a["cond"]]
            elif op == "JNull":
                branch = regs[a["reg"]] is None
            elif op == "JNotEq":
                branch = regs[a["a"]] is not regs[a["b"]]
            elif op == "JAlways":
                branch = True
            else:
                assert op == "JNotLt"
                branch = not (regs[a["a"]] < regs[a["b"]])
            if branch:
                pc += a["offset"]


class BowRecoveryTests(unittest.TestCase):
    def test_exact_equipped_bows_receive_one_half_stock_automatic_duration(self):
        code, fn = fixture()
        assert install_bow_recovery(code, opcode, 0) == 0
        shot_callback = 20 + fn.ops[19].df["offset"].value
        for bow in RAPID_FIRE_CLASSES:
            for slot in (0, 1):
                assert run_shot(code, fn, weapon_class=bow, slot=slot) == (9.0, 18.0, [21], shot_callback)

        for scenario in (
            dict(enabled=False), dict(weapon_class=15763), dict(weapon_class=500), dict(slot=None), dict(stale=True),
            dict(from_player=False), dict(is_weapon_skill=False), dict(has_game=False),
        ):
            assert run_shot(code, fn, **scenario) == (18.0, 18.0, [21], shot_callback)
        assert run_shot(code, fn, recovery=0.0) == (0.0, 0.0, [21], shot_callback)
        assert run_shot(code, fn, automatic=False) == (9.0, 18.0, [], shot_callback)
        assert len(fn.ops) == len(fn.debuginfo.value) == fn.nops.value
        assert len(fn.regs) == fn.nregs.value

    def test_different_call_site_is_not_rewritten(self):
        code, fn = fixture()
        fn.ops[21].df["fun"].value = 1508
        with self.assertRaisesRegex(ValueError, "does not match"):
            install_bow_recovery(code, opcode, 0)


if __name__ == "__main__":
    unittest.main()
