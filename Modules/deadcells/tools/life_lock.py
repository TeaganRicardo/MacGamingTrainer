"""Prevent native Hero health debits in Entity.applyAttackResult without frame-based healing."""

from opcode_patch import OpcodeBlock, expect, splice

ENTITY_APPLY_ATTACK = 852
_SINGLE_HP_DECR = 49
_NORMAL_SUB = 207


def _guard_living_hero(block, enabled_global):
    """Jump to 'stock' unless lifeLock is enabled and r0 is the living current Hero."""
    block.jump("JFalse", "stock", cond=block.global_(7, enabled_global))
    game = block.field(146, block.global_(1013, 429), 5)
    block.jump("JNull", "stock", reg=game)
    hero = block.field(323, game, 20)
    block.jump("JNull", "stock", reg=hero)
    block.jump("JNotEq", "stock", a=0, b=hero)
    zero = block.const(3, 1)  # code.ints[1] == 0
    block.jump("JSGte", "stock", a=zero, b=block.field(3, 0, 51))  # life <= 0
    return zero


def install_life_lock_guard(code, encode, enabled_global):
    function = code.fn(ENTITY_APPLY_ATTACK)
    if code.full_func_name(function) != "Entity.applyAttackResult" or len(function.ops) < 227:
        raise ValueError("The pinned Dead Cells health debit target changed.")
    if code.ints[1].value != 0 or code.ints[13].value != 1:
        raise ValueError("The pinned Dead Cells integer constants 0/1 changed.")

    # install_one_hit_guard splices before the cap at index 133 before us; shift Site B by that delta.
    delta = len(function.ops) - 227
    site_b = _NORMAL_SUB + delta

    expect(function, _SINGLE_HP_DECR - 1, "Field", dst=4, obj=0, field=51)
    expect(function, _SINGLE_HP_DECR, "Decr", dst=4)
    expect(function, _SINGLE_HP_DECR + 1, "SetField", obj=0, field=51, src=4)

    expect(function, site_b, "Field", dst=14, obj=0, field=51)
    expect(function, site_b + 1, "Sub", dst=14, a=14, b=11)
    expect(function, site_b + 2, "SetField", obj=0, field=51, src=14)

    # Site B (normal / capped / uncapped / lethal hit): zero r11 before life -= r11.
    # r11 is dead after op 208 (overwritten at op 215). Native r1.dmg and onDamage run untouched.
    normal_block = OpcodeBlock(function, encode)
    zero = _guard_living_hero(normal_block, enabled_global)
    normal_block.emit("Mov", dst=11, src=zero)
    normal_block.mark("stock")
    splice(function, site_b, normal_block.finish())

    # Site A (1-HP-per-hit branch): replace Decr r4 with Sub r4, r4, step (0 when guarded, 1 otherwise).
    single_block = OpcodeBlock(function, encode)
    step = single_block.const(3, 13)  # code.ints[13] == 1
    zero_a = _guard_living_hero(single_block, enabled_global)
    single_block.emit("Mov", dst=step, src=zero_a)
    single_block.mark("stock")
    ops_a = single_block.finish()
    splice(function, _SINGLE_HP_DECR, ops_a)
    function.ops[_SINGLE_HP_DECR + len(ops_a)] = encode("Sub", {"dst": 4, "a": 4, "b": step})

    return [code.functions.index(function)]
