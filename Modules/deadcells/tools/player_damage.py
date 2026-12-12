"""Attribute both outgoing damage controls at the native hit, not at weapon creation."""

from opcode_patch import OpcodeBlock, expect, splice

ATTACK_UPDATE_DAMAGE = 35956
ENTITY_APPLY_ATTACK = 852
_BEFORE_CRITICAL = 269
_UNCAPPED = 200


def _player_hit(block, attack, target, secondary):
    """Share the current Hero / hostile Mob boundary across both calculations."""
    game = block.field(146, block.global_(1013, 429), 5)
    block.jump("JNull", "stock", reg=game)
    hero = block.field(323, game, 20)
    block.jump("JNull", "stock", reg=hero)
    level = block.field(134, hero, 25)
    block.jump("JNull", "stock", reg=level)
    block.jump("JNotEq", "stock", a=block.field(134, target, 25), b=level)
    block.jump("JNotEq", "stock", a=block.field(401, target, 108), b=block.field(401, level, 20))
    block.jump("JTrue", "stock", cond=block.field(7, target, 99))  # isObstructingTrap
    block.jump("JFalse", "stock", cond=block.call(7, 6007, target, block.global_(966, 397)))

    # DiveAttack and native createFromDot use Hero directly. A weapon is
    # optional, but when present it must belong to the current Hero.
    weapon = block.field(322, attack, 8)
    block.jump("JNull", "source", reg=weapon)
    block.jump("JNotEq", "stock", a=block.field(323, weapon, 0), b=hero)
    block.mark("source")
    source = block.field(171, attack, 7)
    block.jump("JEq", "owned", a=source, b=hero)
    block.jump("JEq", "owned", a=attack, b=block.global_(321, secondary))
    block.jump("JNull", "stock", reg=source)
    block.jump("JNotEq", "stock", a=block.field(134, source, 25), b=level)

    # Pets, deployables, grenades and their projectiles retain an Entity
    # parent. teamHero alone would include neutral props and friendly NPCs.
    parent = block.field(171, source, 118)
    block.jump("JEq", "owned", a=parent, b=hero)
    block.jump("JNull", "independent", reg=parent)
    block.jump("JEq", "owned", a=block.field(171, parent, 118), b=hero)
    block.mark("independent")
    # Caltrops and the detached head store their owner outside that chain.
    # Test membership before SafeCast: non-matching casts throw in HashLink.
    block.jump("JFalse", "head", cond=block.call(7, 6007, source, block.global_(2142, 4112)))
    caltrop = block.reg(7511)
    block.emit("SafeCast", dst=caltrop, src=source)
    block.jump("JEq", "owned", a=block.field(323, caltrop, 128), b=hero)
    block.jump("JAlways", "stock")
    block.mark("head")
    block.jump("JFalse", "stock", cond=block.call(7, 6007, source, block.global_(1738, 2586)))
    head = block.reg(5861)
    block.emit("SafeCast", dst=head, src=source)
    skill = block.field(5862, head, 144)
    block.jump("JNull", "stock", reg=skill)
    block.jump("JNotEq", "stock", a=block.field(323, skill, 0), b=hero)
    block.mark("owned")


def install_multiplier(code, encode, percent_global, hundred_ptr, secondary):
    function = code.fn(ATTACK_UPDATE_DAMAGE)
    if (
        code.full_func_name(function) != "tool.atk.$AttackUtils.updateDamages"
        or len(function.ops) != 310
        or code.global_types[percent_global].value != 3
    ):
        raise ValueError("The pinned Dead Cells outgoing damage calculation changed.")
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

    _player_hit(block, 0, 1, secondary)
    # Networking (tag 20) copies a fraction of the already scaled finalDmg.
    block.jump("JTrue", "stock", cond=block.call(7, 1807, 0, block.const(3, 89)))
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


def install_one_hit_guard(code, encode, enabled_global, secondary):
    function = code.fn(ENTITY_APPLY_ATTACK)
    if len(function.ops) != 227 or code.full_func_name(function) != "Entity.applyAttackResult":
        raise ValueError("The pinned Dead Cells uncapped damage branch changed.")
    expect(function, 180, "Call2", dst=14, fun=854, arg0=0, arg1=13)
    expect(function, _UNCAPPED, "GetThis", dst=14, field=51)
    expect(function, 208, "Sub", dst=14, a=14, b=11)

    # r11 is already positive after shields. The capped branch bypasses us.
    block = OpcodeBlock(function, encode)
    block.jump("JFalse", "stock", cond=block.global_(7, enabled_global))
    block.jump("JFalse", "stock", cond=block.call(7, 1814, 1))  # AttackData.isSuccess
    _player_hit(block, 1, 0, secondary)
    block.jump("JTrue", "stock", cond=block.call(7, 6007, 0, block.global_(889, 341)))  # Boss
    # Small hits can still reach this branch on a soft-capped target.
    zero = block.const(6, 1)
    block.jump("JSLt", "lethal", a=block.field(6, 0, 55), b=zero)
    block.jump("JSLte", "stock", a=zero, b=block.field(6, 0, 56))
    block.mark("lethal")
    life = block.field(3, 0, 51)
    block.jump("JSLte", "stock", a=life, b=11)
    block.emit("Mov", dst=11, src=life)
    block.mark("stock")
    splice(function, _UNCAPPED, block.finish())
    return code.functions.index(function)


def _scope_secondary(function, encode, secondary, anchor, dst, attack, target):
    # Preserve native null-source semantics (no triggering another on-hit
    # effect) and the outer packet when hits nest. Never tag a pooled object.
    expect(function, anchor, "Call2", dst=dst, fun=6976, arg0=attack, arg1=target)
    block = OpcodeBlock(function, encode)
    previous = block.global_(321, secondary)
    block.emit("SetGlobal", **{"global": secondary, "src": attack})
    call = function.ops[anchor]
    function.ops[anchor] = encode("SetGlobal", {"global": secondary, "src": previous})
    splice(function, anchor, [*block.finish(), call])


def _scope_lightning(hero, encode, secondary):
    # LightningAoe reads the Hero's affect but puts the victim in both slots.
    # Attribute only this synchronous proc, never other self-damage.
    expect(hero, 11836, "GetGlobal", dst=30, **{"global": 4658})  # LightningAoe
    expect(hero, 13119, "Call2", dst=171, fun=875, arg0=0, arg1=80)  # Hero.getHighestAffectValue
    expect(hero, 13123, "Call3", dst=144, fun=18460, arg0=147, arg1=6, arg2=196)
    _scope_secondary(hero, encode, secondary, 13129, 1, 144, 147)


def install_player_damage(code, encode, percent_global, hundred_ptr, enabled_global, secondary):
    indices = [
        install_multiplier(code, encode, percent_global, hundred_ptr, secondary),
        install_one_hit_guard(code, encode, enabled_global, secondary),
    ]
    hero = code.fn(2155)
    _scope_lightning(hero, encode, secondary)
    indices.append(code.functions.index(hero))
    # Native player effects with an intentionally anonymous packet. Exclude
    # HeroAttackSource:651: its damage already derives from the first finalDmg.
    for identifier, anchors, dst, attack, target in (
        (2017, (498,), 2, 3, 28),  # Hero.onDamage retaliation
        (1076, (160,), 3, 15, 0),  # Mob.onDirectHitFromHero
        (1083, (60,), 2, 14, 0),  # Mob.bleedStackExplosion
        (18735, (600, 552, 459, 168), 3, 8, 2),  # HeroAttackSource.extraDamageEffects
        (21217, (233, 116), 2, 29, 6),  # MobAttackTarget.extraDamageEffects
    ):
        function = code.fn(identifier)
        for anchor in anchors:
            _scope_secondary(function, encode, secondary, anchor, dst, attack, target)
        indices.append(code.functions.index(function))
    return indices
