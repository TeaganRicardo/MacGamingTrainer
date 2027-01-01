"""Attribute both outgoing damage controls at the native hit, not at weapon creation."""

from opcode_patch import OpcodeBlock, expect, splice

ATTACK_UPDATE_DAMAGE = 35956
ENTITY_APPLY_ATTACK = 852
_BEFORE_CRITICAL = 269
_AFTER_SHIELDS = 133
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
    return hero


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


def _cast_member(block, object_reg, instance_type, class_type, class_global, absent):
    block.jump("JFalse", absent, cond=block.call(7, 6007, object_reg, block.global_(class_type, class_global)))
    instance = block.reg(instance_type)
    block.emit("SafeCast", dst=instance, src=object_reg)
    return instance


def _phase_life(block, hero, life):
    """Produce the next stock encounter boundary, not an artificial death."""
    zero, one = block.const(3, 1), block.const(3, 13)
    four = block.const(3, 3)
    floor = block.reg(3)
    block.emit("Mov", dst=floor, src=zero)
    ratio = block.reg(6)
    strict = block.reg(7)
    block.emit("Bool", dst=strict, value=True)

    # Giant Eye is a Mob rather than a Boss: the native phase table belongs to
    # the eye and its index belongs to the Giant. The hands and tentacles
    # remain ordinary lethal targets with their native death/owner callbacks.
    eye = _cast_member(block, 0, 1484, 1486, 1575, "boss")
    giant = block.field(1476, eye, 222)
    block.jump("JNull", "stock", reg=giant)
    steps, level = block.reg(37), block.reg(3)
    block.emit("Field", dst=steps, obj=eye, field=227)
    block.emit("Field", dst=level, obj=giant, field=222)
    block.jump("JAlways", "steps")

    block.mark("boss")
    boss = _cast_member(block, 0, 526, 889, 341, "phaseDone")
    # Collector uses health-triggered potion phases, and the real terminal hit
    # requires a living Hero who drank the potion (7683). Do not make each
    # early lethal hit bounce back to oldLife, or synthesize the potion effect.
    collector = _cast_member(block, boss, 1465, 1463, 1564, "hand")
    phase = block.field(3, collector, 235)
    block.jump("JNotEq", "collectorDrink", a=phase, b=four)
    block.jump("JNotEq", "collectorDrink", a=block.field(171, 1, 7), b=hero)
    block.jump("JSGte", "collectorDrink", a=zero, b=block.field(3, hero, 51))
    block.jump("JTrue", "collectorDrink", cond=block.field(7, hero, 91))
    block.jump("JTrue", "phaseDone", cond=block.call(7, 873, hero, block.const(3, 161)))
    block.mark("collectorDrink")
    block.emit("Bool", dst=strict, value=False)
    drink = block.field(3, collector, 248)
    block.emit("Float", dst=ratio, ptr=28)  # 90%, fourth and later drinks
    for number, value in ((1, 49), (2, 35), (3, 2)):
        next_label = f"drinkAfter{number}"
        block.jump("JNotEq", next_label, a=drink, b=block.const(3, (13, 14, 15)[number - 1]))
        block.emit("Float", dst=ratio, ptr=value)  # 40%, 55%, 70%
        block.jump("JAlways", "threshold")
        block.mark(next_label)
    # In the fourth drink stage, health cannot trigger the potion before
    # phase 4. Let the native timer transition and the next real hit progress.
    block.jump("JSLt", "waitPhase", a=phase, b=four)
    block.jump("JAlways", "threshold")

    # Hand of the King uses its own health thresholds (10454), not levelUpSteps.
    block.mark("hand")
    hand = _cast_member(block, boss, 1790, 1788, 2860, "gardener")
    action = block.field(1791, hand, 239)
    for action_global in (10113, 10114):
        block.jump("JEq", "waitPhase", a=action, b=block.global_(1791, action_global))
    phase = block.field(3, hand, 237)
    block.emit("Bool", dst=strict, value=False)
    block.emit("Float", dst=ratio, ptr=120)  # 85%
    block.jump("JEq", "threshold", a=phase, b=zero)
    block.emit("Float", dst=ratio, ptr=49)  # 40%
    block.jump("JEq", "threshold", a=phase, b=one)
    block.jump("JAlways", "phaseDone")

    # Scarecrow's onDamage advances quarter counters and schedules the next
    # phase, so repeated damage must not jump a pending phase boundary.
    block.mark("gardener")
    gardener = _cast_member(block, boss, 1721, 1719, 2526, "bossSteps")
    block.jump("JTrue", "waitPhase", cond=block.field(7, gardener, 292))
    quarter = block.field(3, gardener, 293)
    block.jump("JSGte", "phaseDone", a=one, b=quarter)
    block.emit("Decr", dst=quarter)
    numerator, denominator = block.reg(6), block.reg(6)
    block.emit("ToSFloat", dst=numerator, src=quarter)
    block.emit("ToSFloat", dst=denominator, src=block.field(3, gardener, 294))
    block.emit("SDiv", dst=ratio, a=numerator, b=denominator)
    block.jump("JAlways", "threshold")

    # Boss.checkForLevelUp (4456) reads the actual phase table, including
    # Boss Rush variants. Respect gaps (Queen cut-screen / Beholder tentacles)
    # and do not invoke any conditions or transition callbacks ourselves.
    block.mark("bossSteps")
    block.emit("Field", dst=steps, obj=boss, field=223)
    block.emit("Field", dst=level, obj=boss, field=222)
    block.mark("steps")
    block.jump("JNull", "stock", reg=steps)
    count = block.field(3, steps, 0)
    array = block.field(11, steps, 1)
    index, future = block.reg(3), block.reg(7)
    block.emit("Mov", dst=index, src=zero)
    block.emit("Bool", dst=future, value=False)
    block.mark("nextStep")
    block.jump("JSGte", "noStep", a=index, b=count)
    raw, row = block.reg(9), block.reg(12598)
    block.emit("GetArray", dst=raw, array=array, index=index)
    block.emit("ToVirtual", dst=row, src=raw)
    row_level = block.field(3, row, 1)
    block.emit("Incr", dst=index)
    block.jump("JSLt", "nextStep", a=row_level, b=level)
    block.jump("JEq", "currentStep", a=row_level, b=level)
    block.emit("Bool", dst=future, value=True)
    block.jump("JAlways", "nextStep")
    block.mark("currentStep")
    block.emit("Field", dst=ratio, obj=row, field=2)
    block.jump("JAlways", "threshold")
    block.mark("noStep")
    block.jump("JFalse", "phaseDone", cond=future)
    block.mark("waitPhase")
    block.emit("Mov", dst=floor, src=life)
    block.jump("JAlways", "phaseDone")

    block.mark("threshold")
    # Match native life/maxLife inequality exactly, retaining positive HP for
    # the stock phase transition. For strict '<', decrement an exact boundary.
    max_life = block.reg(6)
    block.emit("ToSFloat", dst=max_life, src=block.field(3, 0, 53))
    block.emit("ToInt", dst=floor, src=block.binary("Mul", 6, max_life, ratio))
    block.jump("JFalse", "positiveFloor", cond=strict)
    floor_float = block.reg(6)
    block.emit("ToSFloat", dst=floor_float, src=floor)
    block.jump("JNotGte", "positiveFloor", a=block.binary("SDiv", 6, floor_float, max_life), b=ratio)
    block.emit("Decr", dst=floor)
    block.mark("positiveFloor")
    block.jump("JSGte", "phaseDone", a=floor, b=one)
    block.emit("Mov", dst=floor, src=one)
    block.mark("phaseDone")
    return floor, zero


def install_one_hit_guard(code, encode, enabled_global, secondary):
    function = code.fn(ENTITY_APPLY_ATTACK)
    if len(function.ops) != 227 or code.full_func_name(function) != "Entity.applyAttackResult":
        raise ValueError("The pinned Dead Cells damage settlement changed.")
    expect(function, 132, "JSGte", a=14, b=11, offset=77)  # fully absorbed: no life debit
    expect(function, _AFTER_SHIELDS, "Mov", dst=13, src=11)
    expect(function, 180, "Call2", dst=14, fun=854, arg0=0, arg1=13)
    expect(function, _UNCAPPED, "GetThis", dst=14, field=51)
    expect(function, 208, "Sub", dst=14, a=14, b=11)

    # Every real HP-debit path shares this point before the native soft cap.
    # Keep blocked/missed hits, immunity, the 1-HP protected branch, and fully
    # absorbed hits stock. Preserve native damage accounting and callbacks.
    block = OpcodeBlock(function, encode)
    block.jump("JFalse", "stock", cond=block.global_(7, enabled_global))
    block.jump("JFalse", "stock", cond=block.call(7, 1814, 1))  # AttackData.isSuccess
    hero = _player_hit(block, 1, 0, secondary)
    life = block.field(3, 0, 51)
    floor, zero = _phase_life(block, hero, life)
    block.emit("Sub", dst=11, a=life, b=floor)
    block.jump("JSGte", "settle", a=11, b=zero)
    block.emit("Mov", dst=11, src=zero)  # already below a pending phase threshold
    block.mark("settle")
    block.jump("JAlways", "uncapped")
    block.mark("stock")
    # Relative to the inserted body, land on the unmodified native branch.
    block.labels["uncapped"] = len(block.ops) + _UNCAPPED - _AFTER_SHIELDS
    splice(function, _AFTER_SHIELDS, block.finish())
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
