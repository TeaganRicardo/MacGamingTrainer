"""The jump toggle lifts the count limit, preserving native movement conditions."""

from itertools import product
from pathlib import Path
import sys
from types import SimpleNamespace

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from air_jump import patch_air_jump  # noqa: E402


def op(instruction, operands):
    return SimpleNamespace(op=instruction, df={key: SimpleNamespace(value=value) for key, value in operands.items()})


# The actual control-flow slice around AirJump.canUse's pinned count gate.
# Category/weapon limits are native inputs and early movement vetoes land at 74.
def stock():
    return [op("Nop", {}) for _ in range(69)] + [
        op("JSLt", {"a": 11, "b": 14, "offset": 2}),
        op("Bool", {"dst": 12, "value": False}),
        op("JAlways", {"offset": 1}),
        op("Bool", {"dst": 12, "value": True}),
        op("JAlways", {"offset": 1}),
        op("Bool", {"dst": 12, "value": False}),
        op("JFalse", {"cond": 12, "offset": 140}),
        op("Nop", {}),
    ]


def splice(ops):
    function = SimpleNamespace(ops=ops, regs=[SimpleNamespace(value=7)] * 13)
    code = SimpleNamespace(
        functions=[None, function],
        global_types=[SimpleNamespace(value=7)],
        fn=lambda _: function,
    )
    assert patch_air_jump(code, 0, op) == 1


def admitted(ops, count, capacity, enabled, earlier_gate):
    pc = 69 if earlier_gate else 74
    registers = {11: count, 14: capacity}
    while pc < 76:
        current = ops[pc]
        arguments = {key: field.value for key, field in current.df.items()}
        if current.op == "JSLt" and registers[arguments["a"]] < registers[arguments["b"]]:
            pc += arguments["offset"]
        elif current.op == "Bool":
            registers[arguments["dst"]] = arguments["value"]
        elif current.op == "GetGlobal":
            assert arguments["global"] == 0
            registers[arguments["dst"]] = enabled
        elif current.op == "JAlways":
            pc += arguments["offset"]
        elif current.op == "JFalse" and not registers[arguments["cond"]]:
            pc += arguments["offset"]
        pc += 1
    return pc == 76


if __name__ == "__main__":
    original = stock()
    updated = original[:]
    splice(updated)
    assert [i for i, (before, after) in enumerate(zip(original, updated)) if before is not after] == [70]
    for count, capacity, enabled, earlier_gate in product(range(7), range(1, 5), (False, True), (False, True)):
        assert admitted(updated, count, capacity, enabled, earlier_gate) == (
            earlier_gate and (enabled or count < capacity)
        )
        if not enabled:
            assert admitted(updated, count, capacity, enabled, earlier_gate) == admitted(
                original, count, capacity, enabled, earlier_gate
            )
    wrong = stock()
    wrong[73] = op("JAlways", {"offset": 2})
    try:
        splice(wrong)
    except ValueError:
        pass
    else:
        raise AssertionError("Changed jump gate accepted.")
    print("deadcells_air_jump_ok")
