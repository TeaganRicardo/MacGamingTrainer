"""Scale newly materialized enemy cells, without altering stock loot selection."""

_DELAYED_LOOT = 2385
_GENERIC_CELL = 2204
_INSERT_AT = 301


def install_enemy_cell_drops(code, encode, bonus_global):
    function = code.fn(_DELAYED_LOOT)
    # The only delayed-queue writer is Level.dropMobLoots (2383); the
    # non-enemy caller, LoreManager.onDropGold, creates only MoneyGold.
    witnesses = {
        26: ("Call2", {"dst": 13, "fun": 61, "arg0": 6, "arg1": 7}),  # remove from queue
        217: ("Call4", {"dst": 34, "fun": 7335, "arg0": 15, "arg1": 0, "arg2": 4, "arg3": 5}),
        298: ("GetGlobal", {"dst": 36, "global": 4612}),
        299: ("Call2", {"dst": 13, "fun": 6007, "arg0": 25, "arg1": 36}),
        300: ("JFalse", {"cond": 13, "offset": 31}),
    }
    if (
        code.full_func_name(function) != "pr.Level.updatedDelayedLoots"
        or len(function.ops) != 334
        or any(
            (operation.op, {name: value.value for name, value in operation.df.items()}) != expected
            for index, expected in witnesses.items()
            for operation in (function.ops[index],)
        )
    ):
        raise ValueError("The supported native Dead Cells enemy cell drop seam was not found.")

    cell_definition = code.types[_GENERIC_CELL].definition
    value_field = next(
        index for index, field in enumerate(cell_definition.resolve_fields(code)) if field.name.resolve(code) == "value"
    )
    bonus, compare, cell, count = range(len(function.regs), len(function.regs) + 4)
    register_type = type(function.regs[0])
    function.regs.extend(register_type(kind) for kind in (3, 3, _GENERIC_CELL, 3))
    operations = (
        ("GetGlobal", {"dst": bonus, "global": bonus_global}),
        ("Int", {"dst": compare, "ptr": code.add_i32(0).value}),
        ("JEq", {"a": bonus, "b": compare, "offset": 6}),
        ("Int", {"dst": compare, "ptr": code.add_i32(1).value}),
        ("Add", {"dst": bonus, "a": bonus, "b": compare}),
        ("UnsafeCast", {"dst": cell, "src": 25}),  # The stock Std.is above proved it.
        ("Field", {"dst": count, "obj": cell, "field": value_field}),
        ("Mul", {"dst": count, "a": count, "b": bonus}),
        ("SetField", {"obj": cell, "field": value_field, "src": count}),
    )

    # Leave the native queue and branches untouched except for re-anchoring.
    # No pinned switch/table crosses this seam.
    length = len(operations)
    for index, operation in enumerate(function.ops):
        if operation.op == "Switch":
            offsets = [*(entry.value for entry in operation.df["offsets"].value), operation.df["end"].value]
            if any((index >= _INSERT_AT) != (index + 1 + offset > _INSERT_AT) for offset in offsets):
                raise ValueError("A native loot switch crosses the enemy cell drop seam.")
        offset = operation.df.get("offset")
        if offset is not None:
            destination = index + 1 + offset.value
            offset.value += length * (int(destination > _INSERT_AT) - int(index >= _INSERT_AT))
    function.ops[_INSERT_AT:_INSERT_AT] = [encode(op, args) for op, args in operations]
    debug = function.debuginfo.value
    debug[_INSERT_AT:_INSERT_AT] = [debug[_INSERT_AT]] * length
    for _, position in function.assigns:
        if position.value > _INSERT_AT:
            position.value += length
    function.nops.value = len(function.ops)
    function.nregs.value = len(function.regs)
    return code.functions.index(function)
