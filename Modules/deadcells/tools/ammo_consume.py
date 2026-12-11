"""Preserve native ammunition for a verified set of single-bow shots."""

BASE_CONSUME_AMMO = 1845
BULLET_SHOOT_FROM_WEAPON = 1741
# Close Combat (Infantry), Fast, Long (Sniper), Precise, and Start (Beginner)
# bows each use one stock Weapon.consumeAmmo debit and one ordinary Bullet.
_BOW_CLASSES = ((15742, 3867), (15763, 3888), (15793, 3918), (15811, 3936), (15837, 3962))


def _shape(operation):
    return operation.op, {name: value.value for name, value in operation.df.items()}


def install_ammo_guards(code, encode, enabled_global):
    debit = code.fn(BASE_CONSUME_AMMO)
    link = code.fn(BULLET_SHOOT_FROM_WEAPON)
    if (
        len(debit.ops) != 840
        or _shape(debit.ops[143]) != ("Field", {"dst": 10, "obj": 9, "field": 6})
        or _shape(debit.ops[145]) != ("JSLt", {"a": 24, "b": 10, "offset": 2})
        or _shape(debit.ops[299]) != ("JAlways", {"offset": 1})
        or _shape(debit.ops[301]) != ("SetField", {"obj": 9, "field": 6, "src": 28})
        or len(link.ops) != 289
        or _shape(link.ops[284]) != ("JFalse", {"cond": 32, "offset": 2})
        or _shape(link.ops[286]) != ("SetThis", {"field": 150, "src": 15})
        or any(code.global_types[index].value != kind for index, kind in _BOW_CLASSES)
    ):
        raise ValueError("The native Dead Cells bow ammo debit and projectile ownership did not match.")

    for function, seam, weapon in ((debit, 301, 0), (link, 286, 1)):
        start = len(function.regs)
        enabled, game_class, game, hero, owner, item, manager, current, count, zero = range(start, start + 10)
        classes = range(start + 10, start + 10 + len(_BOW_CLASSES))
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
        for slot, (index, _) in zip(classes, _BOW_CLASSES):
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
        emit("Field", dst=count, obj=item, field=6)  # InventItem.ammo
        emit("Int", dst=zero, ptr=1)
        stock("JSGte", a=zero, b=count)

        # Paired conditional skips: a free shot has no retrieval credit.
        # Paid ammunition and all projectiles already in flight retain stock behavior.
        emit("JAlways", offset=1)
        for branch in native_path:
            instructions[branch][1]["offset"] = len(instructions) - branch - 1

        register_type = type(function.regs[0])
        function.regs.extend(register_type(kind) for kind in (
            7, 1013, 146, 323, 323, 83, 343, 322, 3, 3, *(kind for _, kind in _BOW_CLASSES)
        ))
        if function is link:
            link.ops[284].df["offset"].value += len(instructions)
        function.ops[seam:seam] = [encode(op, args) for op, args in instructions]
        function.debuginfo.value[seam:seam] = [function.debuginfo.value[seam]] * len(instructions)
        function.nops.value = len(function.ops)
        function.nregs.value = len(function.regs)

    return [code.functions.index(function) for function in (debit, link)]
