"""Preserve equipped ranged ammunition without assigning recovery credit to free shots."""

BASE_CONSUME_AMMO = 1845
BULLET_SHOOT_FROM_WEAPON = 1741
DUAL_BOW_SHOOT = 35307
BULLET_BLADE_EXECUTE = 35214
FROST_MAIN_SHOOT = 35356
FROST_OFF_SHOOT = 35365
OFFHAND_DEBIT = 35359
OFFHAND_GET_MAIN = 35358

_FROST_MAIN = (15767, 3892)
_FROST_OFF = (15769, 3894)

_AMMO_CLASSES = (
    (15735, 3860), (15738, 3863), (15742, 3867), (15757, 3882), (15763, 3888), (15766, 3891), (15778, 3903),
    (15793, 3918), (15796, 3921), (15798, 3923), (15811, 3936), (15831, 3956), (15837, 3962), (15844, 3969),
)


def _shape(operation):
    return operation.op, {
        name: [entry.value for entry in value.value] if isinstance(value.value, list) else value.value
        for name, value in operation.df.items()
    }


def _equipped(emit, stock, weapon, game_class, game, hero, owner, item, manager, current):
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


def _paired_main(emit, stock, main, klass, enabled, off_item, ammo, paired, hero, owner, manager, current):
    stock("JNull", reg=main)
    emit("GetGlobal", dst=klass, **{"global": _FROST_MAIN[0]})
    emit("Call2", dst=enabled, fun=6007, arg0=main, arg1=klass)
    stock("JFalse", cond=enabled)
    emit("Field", dst=owner, obj=main, field=0)
    stock("JNotEq", a=hero, b=owner)
    emit("Field", dst=ammo, obj=main, field=1)
    stock("JNull", reg=ammo)  # Native offhand debit also requires the main item.
    # Stock getMainWeapon searches by kind. The two hands have distinct
    # InventItems and reciprocal pairedItem links, including when swapped.
    emit("Field", dst=paired, obj=off_item, field=1)
    stock("JNotEq", a=paired, b=ammo)
    emit("Field", dst=paired, obj=ammo, field=1)
    stock("JNotEq", a=paired, b=off_item)
    emit("Call2", dst=current, fun=4799, arg0=manager, arg1=ammo)
    stock("JNotEq", a=current, b=main)


def _insert_guard(function, encode, seam, enabled_global, weapon, *, classes=(), volley_limit=None, offhand=False):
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

    _equipped(emit, stock, weapon, game_class, game, hero, owner, item, manager, current)
    ammo = item
    if offhand:
        # The native offhand debit already resolved the paired main weapon in r2.
        klass = start + len(register_types)
        ammo, paired = klass + 1, klass + 2
        register_types.extend((_FROST_MAIN[1], 83, 83))
        _paired_main(emit, stock, 2, klass, enabled, item, ammo, paired, hero, owner, manager, current)
        stock("JNotEq", a=ammo, b=1)  # Inventory object in the native debit.

    if volley_limit is None:
        zero = start + len(register_types)
        register_types.append(3)
        emit("Field", dst=count, obj=ammo, field=6)  # InventItem.ammo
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



def _frost_shot(function, encode, enabled_global, *, offhand=False):
    # When the stock Frost shot succeeds outside Assist Mode, its finite ammo
    # falls by at least one. Keeping the exact same positive count is the local
    # evidence that the guarded debit kept it; never infer credit from a toggle
    # read at the later projectile link.
    start = len(function.regs)
    free, enabled, game_class, game, hero, owner, item, manager, current, context, assist, before, after, zero = range(
        start, start + 14
    )
    register_types = [7, 7, 1013, 146, 323, 323, 83, 343, 322, 167, 112, 3, 3, 3]
    instructions = []
    native_path = []

    def emit(op, **operands):
        instructions.append((op, operands))
        return len(instructions) - 1

    def stock(op, **operands):
        native_path.append(emit(op, **operands, offset=0))

    emit("Bool", dst=free, value=False)
    emit("GetGlobal", dst=enabled, **{"global": enabled_global})
    stock("JFalse", cond=enabled)
    _equipped(emit, stock, 0, game_class, game, hero, owner, item, manager, current)
    emit("Field", dst=context, obj=game, field=18)  # Game data
    emit("Field", dst=assist, obj=context, field=30)
    emit("JNull", reg=assist, offset=2)
    emit("Field", dst=enabled, obj=assist, field=11)  # Native Infinite Ammo
    stock("JTrue", cond=enabled)
    ammo = item
    if offhand:
        main = start + len(register_types)
        klass, ammo, paired = main + 1, main + 2, main + 3
        register_types.extend((322, _FROST_MAIN[1], 83, 83))
        emit("Call1", dst=main, fun=OFFHAND_GET_MAIN, arg0=0)
        _paired_main(emit, stock, main, klass, enabled, item, ammo, paired, hero, owner, manager, current)
    emit("Field", dst=before, obj=ammo, field=6)
    emit("Int", dst=zero, ptr=1)
    stock("JSGte", a=zero, b=before)
    emit("Bool", dst=free, value=True)
    for branch in native_path:
        instructions[branch][1]["offset"] = len(instructions) - branch - 1

    emit("Call1", dst=3, fun=OFFHAND_DEBIT if offhand else BASE_CONSUME_AMMO, arg0=0)
    emit("JFalse", cond=free, offset=4)
    emit("JFalse", cond=3, offset=2)
    emit("Field", dst=after, obj=ammo, field=6)
    emit("JEq", a=before, b=after, offset=1)
    emit("Bool", dst=free, value=False)

    # The exact stock ordinary-Bullet link ends in updateDir, which does not
    # read recovery credit; clear this shot’s credit before the caller resumes.
    anchor, bullet = (469, 34) if offhand else (32, 16)
    credit = (
        encode("JFalse", {"cond": free, "offset": 2}),
        encode("Null", {"dst": item}),
        encode("SetField", {"obj": bullet, "field": 150, "src": item}),
    )
    function.ops[anchor:anchor] = credit
    function.debuginfo.value[anchor:anchor] = [function.debuginfo.value[anchor]] * len(credit)
    function.ops[:1] = [encode(op, args) for op, args in instructions]
    function.debuginfo.value[:1] = [function.debuginfo.value[0]] * len(instructions)
    register_type = type(function.regs[0])
    function.regs.extend(register_type(kind) for kind in register_types)
    function.nops.value = len(function.ops)
    function.nregs.value = len(function.regs)

def install_ammo_guards(code, encode, enabled_global):
    debit = code.fn(BASE_CONSUME_AMMO)
    link = code.fn(BULLET_SHOOT_FROM_WEAPON)
    volley = code.fn(DUAL_BOW_SHOOT)
    shrapnel = code.fn(BULLET_BLADE_EXECUTE)
    frost_main, frost_off = code.fn(FROST_MAIN_SHOOT), code.fn(FROST_OFF_SHOOT)
    offhand = code.fn(OFFHAND_DEBIT)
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
        or len(frost_main.ops) != 351
        or _shape(frost_main.ops[0]) != ("Call1", {"dst": 3, "fun": BASE_CONSUME_AMMO, "arg0": 0})
        or _shape(frost_main.ops[31]) != ("CallMethod", {"dst": 2, "field": 125, "args": [16, 0, 18, 19, 20]})
        or len(frost_off.ops) != 582
        or _shape(frost_off.ops[0]) != ("Call1", {"dst": 3, "fun": OFFHAND_DEBIT, "arg0": 0})
        or _shape(frost_off.ops[462]) != ("Call1", {"dst": 66, "fun": OFFHAND_GET_MAIN, "arg0": 0})
        or _shape(frost_off.ops[468]) != ("CallMethod", {"dst": 2, "field": 125, "args": [34, 66, 67, 68, 69]})
        or len(offhand.ops) != 831
        or _shape(offhand.ops[0]) != ("Call1", {"dst": 2, "fun": OFFHAND_GET_MAIN, "arg0": 0})
        or _shape(offhand.ops[147]) != ("Field", {"dst": 11, "obj": 1, "field": 6})
        or _shape(offhand.ops[149]) != ("JSLt", {"a": 24, "b": 11, "offset": 2})
        or _shape(offhand.ops[301]) != ("JAlways", {"offset": 1})
        or _shape(offhand.ops[303]) != ("SetField", {"obj": 1, "field": 6, "src": 27})
        or code.global_types[enabled_global].value != 7
        or any(code.global_types[index].value != kind for index, kind in (*_AMMO_CLASSES, _FROST_MAIN, _FROST_OFF))
    ):
        raise ValueError("The native Dead Cells ranged ammo debit, projectile ownership or volley did not match.")

    _insert_guard(debit, encode, 301, enabled_global, 0, classes=(*_AMMO_CLASSES, _FROST_MAIN))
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
    _insert_guard(offhand, encode, 303, enabled_global, 0, classes=(_FROST_OFF,), offhand=True)
    _frost_shot(frost_main, encode, enabled_global)
    _frost_shot(frost_off, encode, enabled_global, offhand=True)
    return [code.functions.index(function) for function in (debit, link, volley, shrapnel, frost_main, frost_off, offhand)]
