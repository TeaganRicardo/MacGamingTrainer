"""Exercise the stock checkout's captured fee waiver and payment branch."""

import sys
import unittest
from pathlib import Path
from types import SimpleNamespace as NS

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from free_shop_purchases import (  # noqa: E402
    SHOP_BUY, SHOP_BUY_SIGNATURE, SHOP_ON_ACTIVATE, SHOP_PICKUP_RECEIPT, SHOP_RECEIPT_CAPTURE,
    install_free_shop_purchases,
)


def number(value):
    return NS(value=value)


def opcode(instruction, payload=None, **operands):
    return NS(op=instruction, df={k: number(v) for k, v in (payload or operands).items()})


def function(size, initial_types):
    regs = [number(i) for i in initial_types]
    return NS(
        ops=[opcode("Nop") for _ in range(size)], regs=regs, nops=number(size),
        nregs=number(len(regs)), debuginfo=number([0] * size), assigns=[],
    )


def patched_shop():
    activate = function(212, [3] * 39)
    buy = function(72, [7761, 323, 111, 7])
    receipt = function(7, [10506, 7, 0, 7761, 323, 111])
    activate.ops[22] = opcode("JSLt", a=11, b=15, offset=97)
    activate.ops[27] = opcode("JFalse", cond=4, offset=84)
    activate.ops[108] = opcode("Bool", dst=4, value=False)
    activate.ops[109] = opcode("Ref", dst=18, src=4)
    activate.ops[110] = opcode("Call3", dst=3, fun=SHOP_BUY, arg0=0, arg1=1, arg2=18)
    activate.ops[111] = opcode("Ret", ret=3)
    activate.ops[116] = opcode("SetEnumField", value=32, field=1, src=0)
    activate.ops[117] = opcode("InstanceClosure", dst=31, fun=SHOP_PICKUP_RECEIPT, obj=32)
    activate.ops[118] = opcode("Ret", ret=31)
    activate.ops[120] = opcode("Refused")
    buy.type = number(SHOP_BUY_SIGNATURE)
    signature = NS(args=[number(i) for i in [7761, 323, 111]])
    buy.resolve_fun = lambda code: signature
    buy.ops[0] = opcode("JNotNull", reg=2, offset=2)
    buy.ops[1] = opcode("Bool", dst=3, value=True)
    buy.ops[2] = opcode("JAlways", offset=1)
    buy.ops[3] = opcode("Unref", dst=3, src=2)
    buy.ops[7] = opcode("Call3", dst=4, fun=1977, arg0=1, arg1=5, arg2=2)
    buy.ops[17] = opcode("Call3", dst=6, fun=819, arg0=1, arg1=7, arg2=5)
    buy.ops[18] = opcode("Ret", ret=3)
    receipt.ops[0] = opcode("JFalse", cond=1, offset=5)
    receipt.ops[1] = opcode("EnumField", dst=3, value=0, construct=0, field=1)
    receipt.ops[3] = opcode("EnumField", dst=4, value=0, construct=0, field=0)
    receipt.ops[4] = opcode("Null", dst=5)
    receipt.ops[5] = opcode("Call3", dst=2, fun=SHOP_BUY, arg0=3, arg1=4, arg2=5)
    receipt.ops[6] = opcode("Ret", ret=2)
    funcs = {SHOP_ON_ACTIVATE: activate, SHOP_BUY: buy, SHOP_PICKUP_RECEIPT: receipt}
    activate.name = "en.inter.ShopBooth.onActivate"
    buy.name = "en.inter.ShopBooth.buy"
    capture = NS(params=[number(323), number(7761)])
    types = {SHOP_RECEIPT_CAPTURE: NS(definition=NS(constructs=[capture]))}
    code = NS(fn=funcs.__getitem__, types=types, full_func_name=lambda fn: fn.name)
    install_free_shop_purchases(code, opcode, 1, number)
    assert [r.value for r in signature.args] == [7761, 323, 111, 7]
    assert [r.value for r in capture.params] == [323, 7761, 7]
    return funcs


def run(shop, method, initial, enabled, calls=None):
    calls = [] if calls is None else calls
    registers = dict(initial)
    function = shop[method]
    pc = 0
    while True:
        op = function.ops[pc]
        pc += 1
        a = {k: v.value for k, v in op.df.items()}
        if op.op == "Nop":
            continue
        if op.op == "GetGlobal":
            assert a["global"] == 1
            registers[a["dst"]] = enabled
        elif op.op == "JTrue":
            if registers[a["cond"]]:
                pc += a["offset"]
        elif op.op == "JFalse":
            if not registers[a["cond"]]:
                pc += a["offset"]
        elif op.op == "JSLt":
            if registers[a["a"]] < registers[a["b"]]:
                pc += a["offset"]
        elif op.op == "JNotNull":
            if registers[a["reg"]] is not None:
                pc += a["offset"]
        elif op.op == "JAlways":
            pc += a["offset"]
        elif op.op == "Bool":
            registers[a["dst"]] = a["value"]
        elif op.op == "Null":
            registers[a["dst"]] = None
        elif op.op == "Ref":
            registers[a["dst"]] = [registers[a["src"]]]
        elif op.op == "Unref":
            registers[a["dst"]] = registers[a["src"]][0]
        elif op.op == "Mov":
            registers[a["dst"]] = registers[a["src"]]
        elif op.op == "SetEnumField":
            registers[a["value"]][a["field"]] = registers[a["src"]]
        elif op.op == "EnumField":
            registers[a["dst"]] = registers[a["value"]][a["field"]]
        elif op.op == "InstanceClosure":
            registers[a["dst"]] = (a["fun"], registers[a["obj"]])
        elif op.op == "Ret":
            return registers.get(a["ret"]), calls
        elif op.op == "Refused":
            return "unaffordable", calls
        elif op.op == "Call4":
            assert a["fun"] == SHOP_BUY
            result, _ = run(shop, SHOP_BUY, {
                index: registers[a[f"arg{index}"]] for index in range(4)
            }, enabled, calls)
            registers[a["dst"]] = result
        elif op.op == "Call3":
            calls.append(a["fun"])
        else:
            raise AssertionError(op.op)


def quote(wallet, *, mimic=False):
    return {0: "booth", 1: "hero", 4: mimic, 11: wallet, 15: 100,
            32: {0: "hero"}}


class FreeShopPurchaseTests(unittest.TestCase):
    def test_deferred_purchases_keep_the_ruling_from_the_accepted_quote(self):
        shop = patched_shop()
        for enabled, wallet, payment in ((True, 0, []), (False, 100, [1977, 819])):
            with self.subTest(enabled=enabled):
                (method, capture), before = run(shop, SHOP_ON_ACTIVATE, quote(wallet), enabled)
                assert before == []
                result, spent = run(shop, method, {0: capture, 1: True}, not enabled)
                assert result is True
                assert spent == payment
                _, cancelled = run(shop, method, {0: capture, 1: False}, not enabled)
                assert cancelled == []

    def test_stock_affordability_and_mimic_fx_mode_stay_unchanged(self):
        shop = patched_shop()
        assert run(shop, SHOP_ON_ACTIVATE, quote(0), False) == ("unaffordable", [])
        assert run(shop, SHOP_ON_ACTIVATE, quote(0, mimic=True), True) == (False, [])
        assert run(shop, SHOP_ON_ACTIVATE, quote(100, mimic=True), False) == (False, [1977, 819])


if __name__ == "__main__":
    unittest.main()
