"""Exercise the emitted enemy-cell value change without launching Dead Cells."""

from pathlib import Path
import sys
from types import SimpleNamespace

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from enemy_cell_drops import install_enemy_cell_drops  # noqa: E402


class Value:
    def __init__(self, value):
        self.value = value


def op(name, args=None):
    return SimpleNamespace(op=name, df={key: Value(value) for key, value in (args or {}).items()})


def patch():
    stock = [op("Nop") for _ in range(334)]
    stock[26] = op("Call2", {"dst": 13, "fun": 61, "arg0": 6, "arg1": 7})
    stock[217] = op("Call4", {"dst": 34, "fun": 7335, "arg0": 15, "arg1": 0, "arg2": 4, "arg3": 5})
    stock[298] = op("GetGlobal", {"dst": 36, "global": 4612})
    stock[299] = op("Call2", {"dst": 13, "fun": 6007, "arg0": 25, "arg1": 36})
    stock[300] = op("JFalse", {"cond": 13, "offset": 31})
    stock[332] = op("JAlways", {"offset": 2 - 332 - 1})
    function = SimpleNamespace(
        ops=stock, regs=[Value(3) for _ in range(45)], nregs=Value(45), nops=Value(334),
        assigns=[], debuginfo=Value([0] * 334),
    )
    fields = [SimpleNamespace(name=SimpleNamespace(resolve=lambda _: "value"))]
    types = {2204: SimpleNamespace(definition=SimpleNamespace(resolve_fields=lambda _: fields))}
    code = SimpleNamespace(
        fn=lambda _: function, full_func_name=lambda _: "pr.Level.updatedDelayedLoots",
        types=types, functions=[function], add_i32=Value,
    )
    assert install_enemy_cell_drops(code, op, 11) == 0
    assert function.nops.value == 343 and function.nregs.value == 49
    assert function.ops[341].df["offset"].value == 2 - 341 - 1
    return function.ops


def materialize(ops, *, base=1, cells=True, slider=1):
    loot = {0: base}
    regs = {13: cells, 25: loot}
    position = 300
    while position <= 309:
        current = ops[position]
        a = {key: value.value for key, value in current.df.items()}
        if current.op == "JFalse" and not regs[a["cond"]]:
            position += a["offset"]
        elif current.op == "GetGlobal":
            assert a["global"] == 11
            regs[a["dst"]] = slider - 1
        elif current.op == "Int":
            regs[a["dst"]] = a["ptr"]
        elif current.op == "JEq" and regs[a["a"]] == regs[a["b"]]:
            position += a["offset"]
        elif current.op == "Add":
            regs[a["dst"]] = regs[a["a"]] + regs[a["b"]]
        elif current.op == "UnsafeCast":
            assert cells
            regs[a["dst"]] = regs[a["src"]]
        elif current.op == "Field":
            regs[a["dst"]] = regs[a["obj"]][a["field"]]
        elif current.op == "Mul":
            regs[a["dst"]] = regs[a["a"]] * regs[a["b"]]
        elif current.op == "SetField":
            regs[a["obj"]][a["field"]] = regs[a["src"]]
        position += 1
    assert position == (310 if cells else 341)
    return loot[0]


if __name__ == "__main__":
    emitted = patch()
    assert materialize(emitted) == 1
    assert materialize(emitted, slider=4) == 4
    assert materialize(emitted, base=2, slider=20) == 40  # Grow value, not the number of objects.
    assert materialize(emitted, cells=False, slider=20) == 1
    # A spawned value is stored on that object, not reapplied at pickup.
    old_drop = materialize(emitted, slider=4)
    next_drop = materialize(emitted, slider=1)
    assert (old_drop, next_drop) == (4, 1)
    print("deadcells_enemy_cell_drops_ok")
