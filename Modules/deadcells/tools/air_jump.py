"""Observe and edit the finite air-jump cap; keep unlimited jumps independent."""

from __future__ import annotations

from opcode_patch import OpcodeBlock, expect, splice

AIR_JUMP_LIMIT_ACTION = 121
_CAN_USE = 34909
_COMPARE = 69
_RESULT = 12
_COUNT_GATE = (
    ("JSLt", {"a": 11, "b": 14, "offset": 2}),
    ("Bool", {"dst": _RESULT, "value": False}),
    ("JAlways", {"offset": 1}),
    ("Bool", {"dst": _RESULT, "value": True}),
    ("JAlways", {"offset": 1}),
    # A veto from an earlier native gate lands here, never in the count override.
    ("Bool", {"dst": _RESULT, "value": False}),
    ("JFalse", {"cond": _RESULT, "offset": 140}),
)


def observe_extra_jumps(update, game, inventory, run):
    """AirJump.canUse computes a cap. blackboard.airJumps counts jumps already spent."""
    result = update.register(3)
    overridden = update.register(7)
    encoded = update.read_global(update.jump_limit, 3)
    native = [
        update.emit("JEq", a=encoded, b=update.constant(0), offset=0),
        update.emit("JNotEq", a=run, b=update.read_global(update.jump_run, 3), offset=0),
    ]
    update.emit("Bool", dst=overridden, value=True)
    update.emit("Sub", dst=result, a=encoded, b=update.constant(1))
    done = [update.emit("JAlways", offset=0)]
    for jump in native:
        update.jump_to(jump, len(update.instructions))
    update.emit("Bool", dst=overridden, value=False)
    # Use the same game modifier and equipped-affix priority as the stock gate.
    for method, owner, key, kind, count in (
        (633, game, 11417, 115, 4),
        (458, inventory, 16180, 13, 3),
        (458, inventory, 16181, 13, 2),
    ):
        active = update.call(method, owner, update.read_global(key, kind))
        next_check = update.emit("JFalse", cond=active, offset=0)
        update.emit("Mov", dst=result, src=update.constant(count))
        done.append(update.emit("JAlways", offset=0))
        update.jump_to(next_check, len(update.instructions))
    update.emit("Mov", dst=result, src=update.constant(1))
    for jump in done:
        update.jump_to(jump, len(update.instructions))
    return result, overridden


def patch_air_jump(code, enabled_global: int, limit_global: int, run_global: int, encode) -> int:
    """Replace the false result on the exhausted-count path, not another veto.

    The caller owns a session-local Bool global. Off is exactly the stock false
    branch; no update loop rewrites the counter or bypasses cadence and input.
    Return the modified function's serialization index for the recipe.
    """
    function = code.fn(_CAN_USE)  # tool.mainSkills.AirJump.canUse
    window = function.ops[_COMPARE : _COMPARE + len(_COUNT_GATE)]
    actual = tuple((op.op, {key: value.value for key, value in op.df.items()}) for op in window)
    if actual != _COUNT_GATE:
        raise ValueError("The installed Dead Cells air-jump count gate does not match.")
    if code.global_types[enabled_global].value != function.regs[_RESULT].value:
        raise ValueError("The Dead Cells air-jump count override needs a Bool global.")
    function.ops[_COMPARE + 1] = encode("GetGlobal", {"dst": _RESULT, "global": enabled_global})
    # Every stock limit (including jumps from earlier branches) converges
    # at this comparison. Register 15 still holds the active Game.
    expect(function, 39, "Call1", dst=15, fun=4737, arg0=6)
    expect(function, 68, "Int", dst=14, ptr=13)
    block = OpcodeBlock(function, encode)
    encoded = block.global_(3, limit_global)
    block.jump("JEq", "compare", a=encoded, b=block.const(3, 1))  # 0: stock
    run = block.field(3, block.field(167, 15, 18), 3)  # Game.data.curRunId
    block.jump("JNotEq", "compare", a=run, b=block.global_(3, run_global))
    block.emit("Sub", dst=14, a=encoded, b=block.const(3, 13))
    block.mark("compare")
    splice(function, _COMPARE, block.finish())
    return code.functions.index(function)
