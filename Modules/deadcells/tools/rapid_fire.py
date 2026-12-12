"""Speed up the equipped Hero's native ranged attack clocks, not game time."""

from opcode_patch import OpcodeBlock, expect, splice

WEAPON_CAST = 1896
SKILL_EXECUTE = 1505
BOW_FIXED_UPDATE = 35122
BOW_CHARGE_EXECUTE = 35120
BOW_EXECUTE = 35121
BOW_HELD_SHOT = 36157
FLAME_TICK = 35344
LIGHTNING_TICK = 35525
RANGED_TAG = 6639


def _equipped_ranged(block, weapon):
    # Main slots only. A stale weapon with the same InventItem, a backpack
    # proc, or an enemy using this skill must keep its own cadence.
    game = block.field(146, block.global_(1013, 429), 5)
    block.jump("JNull", "stock", reg=game)
    hero = block.field(323, game, 20)
    block.jump("JNull", "stock", reg=hero)
    block.jump("JNotEq", "stock", a=block.field(323, weapon, 0), b=hero)
    item = block.field(83, weapon, 1)
    manager = block.field(343, hero, 155)
    current = block.call(322, 4799, manager, item)  # findItemInMain
    block.jump("JNotEq", "stock", a=weapon, b=current)
    ranged = block.call(7, 500, item, block.global_(13, RANGED_TAG))  # InventItem.hasTag
    block.jump("JFalse", "stock", cond=ranged)


def _halve(block, value):
    block.emit("Mul", dst=value, a=value, b=block.const(6, 0))


def _clock(fn, encode, enabled, anchor, weapon, value, *, rate=False):
    block = OpcodeBlock(fn, encode)
    block.jump("JFalse", "stock", cond=block.global_(7, enabled))
    _equipped_ranged(block, weapon)
    # Only touch a freshly read rate or interval; never the shared item data.
    if rate:
        block.emit("Add", dst=value, a=value, b=value)
    else:
        _halve(block, value)
    block.mark("stock")
    splice(fn, anchor, block.finish())


def _recovery(fn, encode, enabled):
    expect(fn, 19, "JFalse", cond=4, offset=2)
    expect(fn, 21, "Call2", dst=3, fun=1507, arg0=0, arg1=6)
    expect(fn, 22, "GetThis", dst=7, field=44)
    expect(fn, 36, "GetThis", dst=2, field=24)
    expect(fn, 37, "Call2", dst=3, fun=2069, arg0=11, arg1=2)

    # OldSkill.execute is shared by weapons, skills and enemies. Remember
    # eligibility across the shot callback even if it switches the active item.
    block = OpcodeBlock(fn, encode)
    rapid = block.reg(7)
    block.emit("Bool", dst=rapid, value=False)
    block.jump("JFalse", "stock", cond=block.global_(7, enabled))
    is_weapon = block.call(7, 6007, 0, block.global_(656, 158))  # Std.is(WeaponSkill)
    block.jump("JFalse", "stock", cond=is_weapon)
    skill = block.reg(21760)
    block.emit("SafeCast", dst=skill, src=0)
    _equipped_ranged(block, block.field(322, skill, 51))
    block.emit("Bool", dst=rapid, value=True)
    block.jump("JFalse", "stock", cond=4)  # no automatic cooldown started
    duration = block.field(6, 0, 21)
    block.jump("JSLte", "stock", a=duration, b=block.const(6, 1))
    _halve(block, duration)
    block.emit("SetField", obj=0, field=21, src=duration)
    block.mark("stock")

    # This lock is a second, parallel timer. Many shots have zero cooldown.
    lock = OpcodeBlock(fn, encode)
    lock.jump("JFalse", "stock", cond=rapid)
    _halve(lock, 2)
    lock.mark("stock")
    splice(fn, 37, lock.finish())
    splice(fn, 22, block.finish())


def install_rapid_fire(code, encode, enabled):
    if (code.global_types[enabled].value != 7 or code.global_types[RANGED_TAG].value != 13
            or (code.floats[0].value, code.floats[1].value) != (0.5, 0.0)):
        raise ValueError("The native Dead Cells ranged timing constants changed.")

    # WeaponSkill.getCastSpeed drives startup, animation and frame events.
    # Leave Weapon.attackSpeed itself alone: Lantern also divides its soul
    # interval by that value, independently of the bow's elapsed charge clock.
    cast = code.fn(WEAPON_CAST)
    expect(cast, 3, "Call1", dst=2, fun=1831, arg0=3)
    expect(cast, 6, "Mul", dst=1, a=1, b=2)
    expect(cast, 7, "Ret", ret=1)
    _clock(cast, encode, enabled, 7, 3, 1, rate=True)
    execute = code.fn(SKILL_EXECUTE)
    _recovery(execute, encode, enabled)

    # A held bow has a separate accumulated charge (e.g. Precise Bow),
    # repeat cadence, skill control lock and bow cooldown. Each is read from
    # its own native source, never from an already scaled interval.
    charge = code.fn(BOW_FIXED_UPDATE)
    expect(charge, 3, "Field", dst=3, obj=0, field=22)
    expect(charge, 4, "Float", dst=5, ptr=3)
    expect(charge, 5, "Add", dst=3, a=3, b=5)
    _clock(charge, encode, enabled, 5, 0, 5, rate=True)
    held = code.fn(BOW_HELD_SHOT)
    expect(held, 176, "Field", dst=9, obj=5, field=20)
    expect(held, 184, "Mul", dst=9, a=9, b=26)
    _clock(held, encode, enabled, 184, 5, 9)
    release = code.fn(BOW_CHARGE_EXECUTE)
    expect(release, 4, "Field", dst=3, obj=4, field=14)
    expect(release, 5, "Call2", dst=1, fun=2069, arg0=2, arg1=3)
    _clock(release, encode, enabled, 5, 0, 3)
    bow = code.fn(BOW_EXECUTE)
    expect(bow, 14, "Field", dst=3, obj=4, field=14)
    expect(bow, 17, "Mul", dst=3, a=3, b=5)
    _clock(bow, encode, enabled, 17, 0, 3)

    # These channels gate each tick separately after the initial wind-up.
    # Leave tick counts, self-damage thresholds, ammo and burst size native.
    channels = [code.fn(FLAME_TICK), code.fn(LIGHTNING_TICK)]
    for tick in channels:
        expect(tick, 10, "Field", dst=6, obj=7, field=23)
        expect(tick, 11, "SafeCast", dst=5, src=6)
        expect(tick, 14, "Mul", dst=5, a=5, b=9)
        _clock(tick, encode, enabled, 14, 0, 5)
    return [code.functions.index(fn) for fn in (cast, execute, charge, held, release, bow, *channels)]
