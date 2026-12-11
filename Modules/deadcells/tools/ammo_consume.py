"""Preserve equipped ranged ammunition without assigning recovery credit to free shots."""

BASE_CONSUME_AMMO = 1845
BULLET_SHOOT_FROM_WEAPON = 1741
DUAL_BOW_SHOOT = 35307
BULLET_BLADE_EXECUTE = 35214

_AMMO_CLASSES = (
    (15735, 3860), (15738, 3863), (15742, 3867), (15757, 3882), (15763, 3888), (15766, 3891), (15778, 3903),
    (15793, 3918), (15796, 3921), (15798, 3923), (15811, 3936), (15831, 3956), (15837, 3962), (15844, 3969),
)


def _shape(operation):
    return operation.op, {
        name: [entry.value for entry in value.value] if isinstance(value.value, list) else value.value
        for name, value in operation.df.items()
    }


def _insert_guard(function, encode, seam, enabled_global, weapon, *, classes=(), volley_limit=None):
    start = len(function.regs)
    enabled, game_class, game, hero, owner, item, manager, current, count = range(start, start + 9)
    register_types = [7, 1013, 146, 323, 323, 83, 343, 322, 3]
    instructions = []
    native_path = []
    eligible_class = []

    def emit(op, **operands):
        instructions.append((op, operands))
        return len(instructions) - 1

    def stock(op, **operands):
        native_path.append(emit(op, **operands, offset=0))

    emit("GetGlobal", dst=enabled, **{"global": enabled_global})
    stock("JFalse", cond=enabled)
    if classes:
        for index, kind in classes:
            slot = start + len(register_types)
            register_types.append(kind)
            emit("GetGlobal", dst=slot, **{"global": index})
            emit("Call2", dst=enabled, fun=6007, arg0=weapon, arg1=slot)  # Std.is
            eligible_class.append(emit("JTrue", cond=enabled, offset=0))
        stock("JAlways")
        for branch in eligible_class:
            instructions[branch][1]["offset"] = len(instructions) - branch - 1

    emit("GetGlobal", dst=game_class, **{"global": 429})
    emit("Field", dst=game, obj=game_class, field=5)  # Game.ME
    stock("JNull", reg=game)
    emit("Field", dst=hero, obj=game, field=20)  # Game.hero
    emit("Field", dst=owner, obj=weapon, field=0)  # Weapon.owner
    stock("JNotEq", a=hero, b=owner)
    stock("JNull", reg=hero)
    emit("Field", dst=item, obj=weapon, field=1)  # Weapon.item
    emit("Field", dst=manager, obj=hero, field=155)  # Hero.weaponsManager
    emit("Call2", dst=current, fun=4799, arg0=manager, arg1=item)  # findItemInMain
    stock("JNotEq", a=current, b=weapon)

    if volley_limit is None:
        zero = start + len(register_types)
        register_types.append(3)
        emit("Field", dst=count, obj=item, field=6)  # InventItem.ammo
        emit("Int", dst=zero, ptr=1)
        stock("JSGte", a=zero, b=count)
        # Skip just the debit/credit write, never the rest of the native method.
        emit("JAlways", offset=1)
    else:
        # These weapons normally run their configured volley until a debit fails.
        # With the debit skipped, preserve that bound using the stock loop index.
        shot_index, volley_exit = volley_limit
        # Native Assist Mode allows the full volley even when the stock count is zero.
        context = start + len(register_types)
        assist = context + 1
        register_types.extend((167, 112))
        emit("Field", dst=context, obj=game, field=18)  # Game context
        emit("Field", dst=assist, obj=context, field=30)
        emit("JNull", reg=assist, offset=2)
        emit("Field", dst=enabled, obj=assist, field=11)  # Assist Mode infinite ammunition
        stock("JTrue", cond=enabled)
        emit("Field", dst=count, obj=item, field=6)
        emit("JSGte", a=shot_index, b=count, offset=volley_exit - seam)

    for branch in native_path:
        instructions[branch][1]["offset"] = len(instructions) - branch - 1

    register_type = type(function.regs[0])
    function.regs.extend(register_type(kind) for kind in register_types)
    function.ops[seam:seam] = [encode(op, args) for op, args in instructions]
    function.debuginfo.value[seam:seam] = [function.debuginfo.value[seam]] * len(instructions)
    function.nops.value = len(function.ops)
    function.nregs.value = len(function.regs)
    return len(instructions)


def install_ammo_guards(code, encode, enabled_global):
    debit = code.fn(BASE_CONSUME_AMMO)
    link = code.fn(BULLET_SHOOT_FROM_WEAPON)
    volley = code.fn(DUAL_BOW_SHOOT)
    shrapnel = code.fn(BULLET_BLADE_EXECUTE)
    if (
        len(debit.ops) != 840
        or _shape(debit.ops[143]) != ("Field", {"dst": 10, "obj": 9, "field": 6})
        or _shape(debit.ops[145]) != ("JSLt", {"a": 24, "b": 10, "offset": 2})
        or _shape(debit.ops[299]) != ("JAlways", {"offset": 1})
        or _shape(debit.ops[301]) != ("SetField", {"obj": 9, "field": 6, "src": 28})
        or len(link.ops) != 289
        or _shape(link.ops[284]) != ("JFalse", {"cond": 32, "offset": 2})
        or _shape(link.ops[286]) != ("SetThis", {"field": 150, "src": 15})
        or len(volley.ops) != 747
        or _shape(volley.ops[378]) != ("JSGte", {"a": 7, "b": 6, "offset": 352})
        or _shape(volley.ops[379]) != ("Call1", {"dst": 31, "fun": BASE_CONSUME_AMMO, "arg0": 0})
        or _shape(volley.ops[433]) != ("CallMethod", {"dst": 2, "field": 125, "args": [50, 0, 51, 52, 53]})
        or _shape(volley.ops[730]) != ("JAlways", {"offset": -354})
        or len(shrapnel.ops) != 984
        or _shape(shrapnel.ops[274]) != ("JFalse", {"cond": 46, "offset": 708})
        or _shape(shrapnel.ops[298]) != ("JSGte", {"a": 6, "b": 18, "offset": 684})
        or _shape(shrapnel.ops[299]) != ("Mov", {"dst": 13, "src": 6})
        or _shape(shrapnel.ops[301]) != ("Call1", {"dst": 23, "fun": BASE_CONSUME_AMMO, "arg0": 0})
        or _shape(shrapnel.ops[601]) != ("CallMethod", {"dst": 2, "field": 125, "args": [67, 0, 68, 69, 70]})
        or _shape(shrapnel.ops[982]) != ("JAlways", {"offset": -687})
        or code.global_types[enabled_global].value != 7
        or any(code.global_types[index].value != kind for index, kind in _AMMO_CLASSES)
    ):
        raise ValueError("The native Dead Cells ranged ammo debit, projectile ownership or volley did not match.")

    _insert_guard(debit, encode, 301, enabled_global, 0, classes=_AMMO_CLASSES)
    length = _insert_guard(link, encode, 286, enabled_global, 1, classes=_AMMO_CLASSES)
    link.ops[284].df["offset"].value += length
    length = _insert_guard(volley, encode, 379, enabled_global, 0, volley_limit=(7, 731))
    volley.ops[378].df["offset"].value += length
    volley.ops[730 + length].df["offset"].value -= length
    # Shrapnel Axes strike in melee first. Only its separate ranged volley
    # needs a bound, and its zero-based shot index is saved before increment.
    length = _insert_guard(shrapnel, encode, 301, enabled_global, 0, volley_limit=(13, 983))
    shrapnel.ops[274].df["offset"].value += length
    shrapnel.ops[298].df["offset"].value += length
    shrapnel.ops[982 + length].df["offset"].value -= length
    return [code.functions.index(function) for function in (debit, link, volley, shrapnel)]
