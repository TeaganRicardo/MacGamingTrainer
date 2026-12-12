"""Execute the movement splice with stock input and physics seams as fixture boundaries."""

from math import isclose, sqrt
from pathlib import Path
import sys
from types import SimpleNamespace

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from free_movement import _splice, install_free_movement  # noqa: E402


class Word:
    def __init__(self, value):
        self.value = value


class Object:
    def __init__(self, fields):
        self.fields = fields


def array(values, width):
    return Object({0: len(values), 1: {i * width: v for i, v in enumerate(values)}})


def encode(op, values):
    return SimpleNamespace(op=op, df={name: Word(value) for name, value in values.items()})


def fn(index, length, witness):
    ops = [encode("Nop", {}) for _ in range(length)]
    for position, name, fields in witness:
        ops[position] = encode(name, fields)
    return SimpleNamespace(
        ops=ops, regs=[Word(3) for _ in range(300)], findex=Word(index), nops=Word(length),
        nregs=Word(300), debuginfo=Word([None] * length), assigns=[],
    )


def fixture():
    hero = fn(2155, 3872, [
        (3620, "Call1", {"dst": 1, "fun": 950, "arg0": 0}),
        (3869, "Add", {"dst": 8, "a": 8, "b": 21}),
        (3870, "SetField", {"obj": 0, "field": 30, "src": 8}),
    ])
    tick = fn(950, 255, [(254, "Call1", {"dst": 1, "fun": 949, "arg0": 0})])
    position = fn(949, 3794, [
        (1814, "GetThis", {"dst": 9, "field": 90}),
        (1958, "GetThis", {"dst": 19, "field": 90}),
        (2062, "Field", {"dst": 25, "obj": 0, "field": 31}),
        (2063, "GetThis", {"dst": 26, "field": 89}),
        (2100, "Add", {"dst": 25, "a": 25, "b": 26}),
        (2101, "SetField", {"obj": 0, "field": 31, "src": 25}),
        (3793, "GetThis", {"dst": 33, "field": 90}),
    ])
    functions = {f.findex.value: f for f in (hero, tick, position)}
    return SimpleNamespace(
        fn=functions.__getitem__, functions=list(functions.values()), global_types=[Word(7), Word(3)],
        add_i32=lambda n: Word(n),
    )


_INTS = {1: 0, 13: 1, 14: 2, 15: 3, 4: 11, 0: 13, 10: 12, 7: 10, 89: 20, 100: 100}
_FLOATS = {1: 0.0, 3: 1.0, 49: 0.4, 0: 0.5}


def execute(ops, start, regs, globals_, calls):
    pc = start
    while pc < len(ops):
        op = ops[pc]
        fields = {key: value.value for key, value in op.df.items()}
        pc += 1
        if op.op in ("Nop", "Label",):
            pass
        elif op.op in ("Field", "GetThis",):
            regs[fields["dst"]] = regs[fields.get("obj", 0)].fields[fields["field"]]
        elif op.op in ("SetField",):
            regs[fields["obj"]].fields[fields["field"]] = regs[fields["src"]]
        elif op.op in ("GetGlobal",):
            regs[fields["dst"]] = globals_[fields["global"]]
        elif op.op == "SetGlobal":
            globals_[fields["global"]] = regs[fields["src"]]
        elif op.op in ("GetMem",):
            regs[fields["dst"]] = regs[fields["bytes"]][regs[fields["index"]]]
        elif op.op in ("Int", "Float",):
            table = _INTS if op.op == "Int" else _FLOATS
            regs[fields["dst"]] = table[fields["ptr"]]
        elif op.op in ("Null", "Bool",):
            regs[fields["dst"]] = fields.get("value")
        elif op.op == "EnumIndex":
            regs[fields["dst"]] = regs[fields["value"]]
        elif op.op == "Incr":
            regs[fields["dst"]] += 1
        elif op.op in ("Mov", "UnsafeCast", "ToDyn", "SafeCast", "Neg", "ToSFloat"):
            value = regs[fields["src"]]
            regs[fields["dst"]] = -value if op.op == "Neg" else value
        elif op.op in ("Add", "Sub", "Mul", "SDiv", "And", "Shl",):
            a, b = (regs[fields[name]] for name in ("a", "b"))
            regs[fields["dst"]] = {
                "Add": lambda: a + b, "Sub": lambda: a - b, "Mul": lambda: a * b,
                "SDiv": lambda: a / b, "And": lambda: a & b, "Shl": lambda: a << b,
            }[op.op]()
        elif op.op == "Ret":
            return
        elif op.op in ("Call1", "Call2", "Call3"):
            args = [regs[fields[f"arg{i}"]] for i in range(int(op.op[-1]))]
            regs[fields["dst"]] = calls[fields["fun"]](*args)
        elif op.op in ("JAlways",):
            pc += fields["offset"]
        elif op.op in ("JTrue", "JFalse",):
            if bool(regs[fields["cond"]]) == (op.op == "JTrue"):
                pc += fields["offset"]
        elif op.op in ("JNull",):
            if regs[fields["reg"]] is None:
                pc += fields["offset"]
        elif op.op in ("JEq", "JNotEq", "JSLt", "JSGt", "JUGte", "JSLte",):
            a, b = (regs[fields[name]] for name in ("a", "b"))
            condition = {
                "JEq": lambda: a == b, "JNotEq": lambda: a != b, "JSLt": lambda: a < b,
                "JSGt": lambda: a > b, "JUGte": lambda: (a & 0xFFFFFFFF) >= (b & 0xFFFFFFFF),
                "JSLte": lambda: a <= b,
            }[op.op]
            if condition():
                pc += fields["offset"]
        else:
            raise AssertionError(f"Unexpected fixture opcode {op.op}")


def sample(code, *, enabled=True, locked=False, is_owner=True, game_exists=True, invert=False,
           keys=(), buttons=(), stick=(0, 0, 0, 0), configured=(18, 21), mode=3, deadzone=None,
           attached_pad=True, velocity=(0.0, 0.0), movement_percent=0):
    x, y = velocity
    left, up, right, down = 11, 12, 13, 10
    remaps = [{down: 90}, {left: 91}, {right: 92}, {right: 301}, {left: 777}, {up: 555, down: 888}]
    profile = Object({i: array([bindings.get(action, -1) for action in range(14)], 4)
                      for i, bindings in enumerate(remaps)})
    values = array(stick, 8)
    device = Object({7: values}) if attached_pad else None
    pad = Object({0: device, 2: 0.18})
    controller = Object({0: mode, 5: pad})
    access = Object({0: controller, 3: deadzone})
    hero = Object({30: x, 31: y, 32: 0.41, 33: -0.07, 89: 0.08, 90: True, 154: access})
    game = Object({20: hero if is_owner else Object(hero.fields.copy())}) if game_exists else None
    logical = {18: 0, 21: 1, 24: 2, 27: 3}
    globals_ = {
        0: enabled,
        1: movement_percent,
        429: Object({5: game}),
        184: Object({5: 1, 6: 2}),
        182: Object({7: array([logical.get(i, -1) for i in range(28)], 4)}),
        458: Object({5: Object({16: Object({13: invert})})}),
    }
    physics = []

    def step(body):
        before_gravity = body.fields[30], body.fields[31]
        execute(code.fn(949).ops, 2062, {0: body}, globals_, calls)
        physics.append((*before_gravity, body.fields[31], body.fields[90]))

    def movement_sticks(_, vertical):
        axes = configured[bool(vertical)]
        return array((axes,) if isinstance(axes, int) else axes, 4)

    calls = {
        950: step, 6298: sqrt, 2072: lambda owner, _: locked, 2435: lambda _: profile,
        8304: lambda key: key in keys, 2446: lambda _, key: bool(mode & 1) and key in buttons,
        2431: movement_sticks,
    }
    execute(code.fn(2155).ops, 3620, {0: hero, 8: x, 21: 0.031}, globals_, calls)
    assert hero.fields[32] == 0.41 and hero.fields[33] == -0.07 and physics[0][3]
    return physics[0][:3], hero.fields[30]


def same(actual, expected):
    assert len(actual) == len(expected)
    assert all(isclose(a, b, abs_tol=1e-12) for a, b in zip(actual, expected)), (actual, expected)


if __name__ == "__main__":
    stock = fixture()
    patched = fixture()
    assert install_free_movement(patched, encode, 0, 1) == (0, 2)

    # Stock has no controllable vertical movement at the fixed physics seam.
    same(sample(stock, keys=(555,))[0], (0.0, 0.0, 0.08))
    same(sample(patched, keys=(555,))[0], (0.0, -0.2, -0.2))
    same(sample(patched, keys=(888,))[0], (0.0, 0.2, 0.2))
    same(sample(patched, keys=(777,))[0], (-0.2, 0.0, 0.0))
    same(sample(patched, keys=(301,))[0], (0.2, 0.0, 0.0))
    same(sample(patched, buttons=(90, 91))[0], (-0.2 / sqrt(2), 0.2 / sqrt(2), 0.2 / sqrt(2)))
    same(sample(patched, keys=(555, 888))[0], (0.0, 0.0, 0.0))
    same(sample(patched, stick=(0.12, -0.75, 0.0, 0.0))[0], (0.0, -0.15, -0.15))
    same(sample(patched, stick=(0.12, -0.75, 0.0, 0.0), deadzone=0.8)[0], (0.0, 0.0, 0.0))
    same(sample(patched, stick=(0.12, -0.75, 0.4, 0.6), configured=(24, 27))[0], (0.08, 0.12, 0.12))
    same(sample(patched, stick=(0.7, 0.6, 0.4, 0.5), configured=((), ()))[0], (0.0, 0.0, 0.0))
    same(sample(patched, stick=(0.2, 0.3, -0.5, 0.5), configured=((18, 24), (21, 27)))[0],
         (-0.06, 0.16, 0.16))
    same(sample(patched, keys=(555, 301), invert=True)[0], (-0.2 / sqrt(2), 0.2 / sqrt(2), 0.2 / sqrt(2)))
    same(sample(patched, keys=(555,), stick=(0.7, 0.6, 0.0, 0.0), mode=1)[0], (0.14, 0.12, 0.12))
    same(sample(patched, stick=(0.7, 0.6, 0.0, 0.0), mode=2)[0], (0.0, 0.0, 0.0))
    same(sample(patched, stick=(0.7, 0.6, 0.0, 0.0), attached_pad=False)[0], (0.0, 0.0, 0.0))

    assert isclose(sample(patched, keys=(301,))[1], 0.2)  # Never add the stock walk impulse twice.
    for veto in ({"enabled": False}, {"locked": True}, {"is_owner": False}, {"game_exists": False}):
        kwargs = {"keys": (555,), "velocity": (0.16, -0.2), **veto}
        assert sample(patched, **kwargs) == sample(stock, **kwargs)

    # The new factor is independent of flight, and used once when both are on.
    assert sample(patched, enabled=False, movement_percent=100) == sample(stock, enabled=False)
    for rate in (25, 100, 175, 300):
        physics, stock_walk = sample(patched, enabled=False, movement_percent=rate, velocity=(0.1, -0.1))
        same(physics, (0.1, -0.1, -0.02))
        assert isclose(stock_walk, 0.1 + 0.031 * rate / 100)
        physics, flight_walk = sample(patched, keys=(301,), movement_percent=rate)
        same(physics, (0.2 * rate / 100, 0.0, 0.0))
        assert isclose(flight_walk, 0.2 * rate / 100)
    for veto in ({"locked": True}, {"is_owner": False}):
        assert sample(patched, movement_percent=300, **veto) == sample(stock, **veto)

    branches = fn(0, 4, [
        (0, "JAlways", {"offset": 2}),  # Cross the splice forward.
        (1, "JAlways", {"offset": 0}),  # Enter the injected code.
        (3, "JAlways", {"offset": -3}),  # Cross it backward.
    ])
    _splice(branches, 2, [encode("Nop", {}), encode("Nop", {})])
    assert [branches.ops[i].df["offset"].value for i in (0, 1, 5)] == [4, 0, -5]

    bad = fixture()
    bad.fn(949).ops[2063].df["field"].value = 90
    try:
        install_free_movement(bad, encode, 0, 1)
    except ValueError:
        pass
    else:
        raise AssertionError("A changed native gravity seam was accepted.")
    print("deadcells_free_movement_ok")
