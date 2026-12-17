"""Check the finite cap, unbounded switch and the native air-jump vetoes together."""

from itertools import product
from pathlib import Path
import sys
from types import SimpleNamespace

from test_deadcells_free_movement import Object, Word, encode, execute, fn
from test_deadcells_head_selector import Builder

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from air_jump import observe_extra_jumps, patch_air_jump  # noqa: E402


def stock():
    function = fn(34909, 76, [
        (35, "JFalse", {"cond": 1, "offset": 38}),
        (39, "Call1", {"dst": 15, "fun": 4737, "arg0": 6}),
        (45, "JAlways", {"offset": 23}),
        (56, "JAlways", {"offset": 12}),
        (67, "JAlways", {"offset": 1}),
        (68, "Int", {"dst": 14, "ptr": 13}),
        (69, "JSLt", {"a": 11, "b": 14, "offset": 2}),
        (70, "Bool", {"dst": 12, "value": False}),
        (71, "JAlways", {"offset": 1}),
        (72, "Bool", {"dst": 12, "value": True}),
        (73, "JAlways", {"offset": 1}),
        (74, "Bool", {"dst": 12, "value": False}),
        (75, "JFalse", {"cond": 12, "offset": 140}),
    ])
    function.regs[12] = Word(7)
    return SimpleNamespace(functions=[function], global_types=[Word(7), Word(3), Word(3)], fn=lambda _: function)


def admitted(code, count, native, enabled, override, same_run, veto):
    # Branches for the gameplay mod, either affix, or unmodified native default.
    start = 35 if veto else {4: 45, 3: 56, 2: 67, 1: 68}[native]
    game = Object({18: Object({3: 100})})
    registers = {1: False, 11: count, 14: native, 15: game}
    execute(code.fn(34909).ops, start, registers, {0: enabled, 1: override + 1, 2: 100 if same_run else 99}, {})
    return registers[12]


class Reading(Builder):
    jump_limit, jump_run = 1, 2

    def read_global(self, index, kind):
        return self.constant({1: self.encoded, 2: 100}.get(index, index))

    def native_call(self, method, args):
        owner, key = args
        assert method == (633 if key == 11417 else 458)
        return key in owner

    def emit(self, opcode, **args):
        if opcode == "Bool":
            return super().emit("Mov", dst=args["dst"], src=self.constant(args["value"]))
        if opcode == "Sub":
            value = self.registers[args["a"]] - self.registers[args["b"]]
            return super().emit("Mov", dst=args["dst"], src=self.constant(value))
        return super().emit(opcode, **args)


if __name__ == "__main__":
    patched = stock()
    assert patch_air_jump(patched, 0, 1, 2, encode) == 0
    for native, override, same_run in product(range(1, 5), (-1, 0, 1, 5, 99), (True, False)):
        fixture = Reading(None, None, None)
        fixture.encoded = override + 1
        limit, overridden = observe_extra_jumps(
            fixture, fixture.constant({11417} if native == 4 else set()),
            fixture.constant({16180, 16181} if native >= 3 else {16181} if native == 2 else set()),
            fixture.constant(100 if same_run else 99),
        )
        expected = override if same_run and override >= 0 else native
        assert fixture.run(limit, overridden) == (expected, same_run and override >= 0)
        for count, enabled, veto in product((*range(7), 98, 99), (False, True), (False, True)):
            assert admitted(patched, count, native, enabled, override, same_run, veto) == (
                not veto and (enabled or count < expected)
            )
    wrong = stock()
    wrong.fn(34909).ops[73] = encode("JAlways", {"offset": 2})
    try:
        patch_air_jump(wrong, 0, 1, 2, encode)
    except ValueError:
        pass
    else:
        raise AssertionError("Changed jump gate accepted.")
    print("deadcells_air_jump_ok")

# CI probe: confirms the local Mac route claims this shard. Not for merge.
