"""Scale the current Hero's attributed weapon hit inside native damage math."""

from opcode_patch import OpcodeBlock, expect, splice

ATTACK_UPDATE_DAMAGE = 35956
_BEFORE_CRITICAL = 269


def install_weapon_hit_damage(code, encode, percent_global, hundred_ptr):
    function = code.fn(ATTACK_UPDATE_DAMAGE)
    if (
        code.full_func_name(function) != "tool.atk.$AttackUtils.updateDamages"
        or len(function.ops) != 310
        or code.global_types[percent_global].value != 3
    ):
        raise ValueError("The pinned Dead Cells weapon-hit damage calculation changed.")
    # r10/r24 are fresh per hit, with native source/target multipliers already
    # applied. Critical, the positive base floor, target cap and negation follow.
    expect(function, 263, "CallMethod", dst=27, field=10, args=[2, 0])
    expect(function, 266, "Mov", dst=10, src=28)
    expect(function, 268, "Mov", dst=24, src=28)
    expect(function, _BEFORE_CRITICAL, "Field", dst=34, obj=0, field=14)
    expect(function, 275, "Mul", dst=28, a=10, b=33)
    expect(function, 299, "Call3", dst=13, fun=35960, arg0=0, arg1=10, arg2=27)
    expect(function, 302, "CallMethod", dst=28, field=9, args=[2, 0])
    expect(function, 306, "Call3", dst=13, fun=35960, arg0=0, arg1=11, arg2=27)

    block = OpcodeBlock(function, encode)
    percent = block.global_(3, percent_global)
    hundred = block.const(3, hundred_ptr)
    block.jump("JEq", "stock", a=percent, b=block.const(3, 1))
    block.jump("JEq", "stock", a=percent, b=hundred)

    # A hero-scaling flag or Hero source alone is insufficient: createFromDot
    # also stamps the player as source for effects on non-player-team victims.
    weapon = block.field(322, 0, 8)
    block.jump("JNull", "stock", reg=weapon)
    game = block.field(146, block.global_(1013, 429), 5)
    block.jump("JNull", "stock", reg=game)
    hero = block.field(323, game, 20)
    block.jump("JNull", "stock", reg=hero)
    block.jump("JNotEq", "stock", a=block.field(171, 0, 7), b=hero)
    block.jump("JNotEq", "stock", a=block.field(323, weapon, 0), b=hero)

    # Only native hostile mobs and positive hit classes. Leave traps, breakable
    # objects and allies to stock. Partial hits retain the native reductions.
    mob_class = block.global_(966, 397)
    block.jump("JFalse", "stock", cond=block.call(7, 6007, 1, mob_class))
    block.jump("JTrue", "stock", cond=block.field(7, 1, 99))
    level = block.field(134, 1, 25)
    block.jump("JNull", "stock", reg=level)
    block.jump("JNotEq", "stock", a=block.field(401, 1, 108), b=block.field(401, level, 20))
    hit = block.field(383, 0, 14)
    ordinal = block.reg(3)
    block.emit("EnumIndex", dst=ordinal, value=hit)
    block.jump("JSGt", "stock", a=ordinal, b=block.const(3, 14))  # Critical (2); Miss/Block are 3/4.

    numerator, denominator = block.reg(6), block.reg(6)
    block.emit("ToSFloat", dst=numerator, src=percent)
    block.emit("ToSFloat", dst=denominator, src=hundred)
    factor = block.binary("SDiv", 6, numerator, denominator)
    block.emit("Mul", dst=10, a=10, b=factor)
    block.emit("Mul", dst=24, a=24, b=factor)
    block.mark("stock")
    splice(function, _BEFORE_CRITICAL, block.finish())
    return code.functions.index(function)
