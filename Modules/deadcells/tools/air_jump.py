"""Lift only the pinned game's exhausted air-jump count check when enabled."""

from __future__ import annotations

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


def patch_air_jump(code, enabled_global: int, encode) -> int:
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
    return code.functions.index(function)
