"""Check the generated post-use branches and their only permitted callback."""

from pathlib import Path
from types import SimpleNamespace
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from no_skill_cooldown import HERO_ON_ACTIVE_SKILL, install_no_skill_cooldown  # noqa: E402


class Operand:
    def __init__(self, value):
        self.value = value


def opcode(op, args):
    return SimpleNamespace(op=op, df={key: Operand(value) for key, value in args.items()})


def asset():
    stock = [opcode("Nop", {}) for _ in range(71)]
    stock[14] = opcode("Call2", {"dst": 9, "fun": 4635, "arg0": 6, "arg1": 11})
    stock[65] = opcode("JFalse", {"cond": 26, "offset": 4})
    stock[70] = opcode("Ret", {"ret": 9})
    fn = SimpleNamespace(ops=stock, regs=[Operand(3) for _ in range(28)], nops=Operand(71),
                         nregs=Operand(28), debuginfo=Operand([100] * 71))
    code = SimpleNamespace(
        fn=lambda index: {HERO_ON_ACTIVE_SKILL: fn}[index], functions=[fn], global_types=[Operand(7)],
        ints=[Operand(0)] * 13 + [Operand(1), Operand(2)],
    )
    return code, fn


def run_block(block, code, *, enabled=True, slot=0, uses=1, remaining=120,
              replaced=False, transformed=False):
    timer = {"remaining": remaining}
    wrapper = {4: timer, 6: uses}
    regs = {1: slot, 6: wrapper, 26: transformed}
    callbacks = []
    pc = 0
    while pc < len(block):
        instruction = block[pc]
        op = instruction.op
        a = {key: value.value for key, value in instruction.df.items()}
        pc += 1
        if op == "GetGlobal":
            assert a["global"] == 0
            regs[a["dst"]] = enabled
        elif op == "Int":
            regs[a["dst"]] = code.ints[a["ptr"]].value
        elif op == "Field":
            regs[a["dst"]] = regs[a["obj"]][a["field"]]
        elif op == "Call2":
            assert a["fun"] == 4579 and (a["arg0"], a["arg1"]) == (0, 12)
            regs[a["dst"]] = None if replaced else wrapper
        elif op == "Call1":
            assert a["fun"] == 1508 and regs[a["arg0"]] is timer
            if timer["remaining"] > 0:
                timer["remaining"] = 0
                callbacks.append("stock_completion")
        elif op == "JFalse":
            if not regs[a["cond"]]:
                pc += a["offset"]
        elif op == "JTrue":
            if regs[a["cond"]]:
                pc += a["offset"]
        else:
            left, right = (regs[a[key]] for key in ("a", "b"))
            if op == "JUGte":
                jump = (left & 0xFFFFFFFF) >= (right & 0xFFFFFFFF)
            elif op == "JSLt":
                jump = left < right
            else:
                assert op == "JNotEq"
                jump = left is not right
            if jump:
                pc += a["offset"]
    assert pc == len(block)
    return timer["remaining"], callbacks


class NoSkillCooldownTests(unittest.TestCase):
    def test_only_same_single_use_items_in_both_equipped_slots_complete(self):
        code, fn = asset()
        stock = fn.ops.copy()
        assert install_no_skill_cooldown(code, opcode, 0) == 0
        assert fn.ops[:70] == stock[:70]
        assert fn.ops[82:] == stock[70:]
        assert len(fn.ops) == len(fn.debuginfo.value) == fn.nops.value
        assert len(fn.regs) == fn.nregs.value
        block = fn.ops[70:82]
        for slot in (0, 1):
            assert run_block(block, code, slot=slot) == (0, ["stock_completion"])
        for cases in (dict(enabled=False), dict(slot=2), dict(slot=-1), dict(uses=2),
                      dict(replaced=True), dict(transformed=True)):
            assert run_block(block, code, **cases) == (120, [])
        assert run_block(block, code, remaining=0) == (0, [])

    def test_does_not_patch_a_different_native_cooldown_call(self):
        code, fn = asset()
        fn.ops[14].df["fun"].value = 4599
        with self.assertRaisesRegex(ValueError, "does not match"):
            install_no_skill_cooldown(code, opcode, 0)


if __name__ == "__main__":
    unittest.main()
