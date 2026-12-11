"""Shorten only the ordinary automatic recovery of verified ranged weapons."""

BOW_RECOVERY_ACTION = 129
OLD_SKILL_EXECUTE = 1505
_INSERT = 22
_AUTO_COOLDOWN_BRANCH = 19
# Stock attacks with positive automatic cooldown longer than control lock:
# Alchemic Carbine, Infantry Bow, Ice Bow, Marksman's Bow, Magic Bow, Hokuto's Bow.
_WEAPON_CLASSES = ((15723, 3848), (15742, 3867), (15766, 3891), (15793, 3918), (15796, 3921), (15798, 3923))


def _shape(operation):
    return operation.op, {key: value.value for key, value in operation.df.items()}


def install_bow_recovery(code, encode, enabled_global: int) -> int:
    """Run once after stock cooldown starts, before the original shot callback."""
    function = code.fn(OLD_SKILL_EXECUTE)
    if (len(function.ops) != 57
            or _shape(function.ops[_AUTO_COOLDOWN_BRANCH]) != ("JFalse", {"cond": 4, "offset": 2})
            or _shape(function.ops[20]) != ("Null", {"dst": 6})
            or _shape(function.ops[21]) != ("Call2", {"dst": 3, "fun": 1507, "arg0": 0, "arg1": 6})
            or _shape(function.ops[_INSERT]) != ("GetThis", {"dst": 7, "field": 44})
            or code.global_types[enabled_global].value != 7
            or any(code.global_types[index].value != kind for index, kind in _WEAPON_CLASSES)
            or (code.floats[0].value, code.floats[1].value) != (0.5, 0.0)):
        raise ValueError("The native Dead Cells automatic weapon cooldown does not match.")

    start = len(function.regs)
    enabled, skill_class, skill, weapon, game_class, game, owner, hero, manager, item, current, duration, factor = range(
        start, start + 13
    )
    instructions = []
    exits = []
    eligible = []

    def emit(op, **operands):
        instructions.append((op, operands))
        return len(instructions) - 1

    def skip(op, **operands):
        exits.append(emit(op, **operands, offset=0))

    emit("GetGlobal", dst=enabled, **{"global": enabled_global})
    skip("JFalse", cond=enabled)

    # OldSkill.execute also handles active skills and enemy attacks.
    emit("GetGlobal", dst=skill_class, **{"global": 158})  # tool.$WeaponSkill
    emit("Call2", dst=enabled, fun=6007, arg0=0, arg1=skill_class)  # Std.is
    skip("JFalse", cond=enabled)
    emit("SafeCast", dst=skill, src=0)
    emit("Field", dst=weapon, obj=skill, field=51)  # WeaponSkill.weapon
    for slot, (index, _) in enumerate(_WEAPON_CLASSES, start + 13):
        emit("GetGlobal", dst=slot, **{"global": index})
        emit("Call2", dst=enabled, fun=6007, arg0=weapon, arg1=slot)
        eligible.append(emit("JTrue", cond=enabled, offset=0))
    skip("JAlways")
    for branch in eligible:
        instructions[branch][1]["offset"] = len(instructions) - branch - 1

    # The actively equipped native weapon instance must be the one firing;
    # a backpack/previously equipped bow or a non-player owner stays stock.
    emit("Field", dst=owner, obj=weapon, field=0)  # Weapon.owner
    emit("GetGlobal", dst=game_class, **{"global": 429})  # pr.$Game
    emit("Field", dst=game, obj=game_class, field=5)  # Game.ME
    skip("JNull", reg=game)
    emit("Field", dst=hero, obj=game, field=20)  # Game.hero
    skip("JNotEq", a=hero, b=owner)
    emit("Field", dst=manager, obj=hero, field=155)  # Hero.weaponsManager
    emit("Field", dst=item, obj=weapon, field=1)  # Weapon.item
    emit("Call2", dst=current, fun=4799, arg0=manager, arg1=item)  # findItemInMain
    skip("JNotEq", a=weapon, b=current)

    # coolDownMaxF, charge, attack animation and native control lock stay stock.
    emit("GetThis", dst=duration, field=21)  # OldSkill.coolDownF
    emit("Float", dst=factor, ptr=1)  # 0.0
    skip("JNotLt", a=factor, b=duration)
    emit("Float", dst=factor, ptr=0)  # 0.5
    emit("Mul", dst=duration, a=duration, b=factor)
    emit("SetThis", field=21, src=duration)
    for index in exits:
        instructions[index][1]["offset"] = len(instructions) - index - 1

    register_type = type(function.regs[0])
    function.regs.extend(register_type(kind) for kind in (
        7, 656, 21760, 322, 1013, 146, 323, 323, 343, 83, 322, 6, 6, *(kind for _, kind in _WEAPON_CLASSES)
    ))
    function.ops[_AUTO_COOLDOWN_BRANCH].df["offset"].value += len(instructions)
    function.ops[_INSERT:_INSERT] = [encode(op, args) for op, args in instructions]
    function.debuginfo.value[_INSERT:_INSERT] = [function.debuginfo.value[_INSERT - 1]] * len(instructions)
    function.nops.value = len(function.ops)
    function.nregs.value = len(function.regs)
    return code.functions.index(function)
