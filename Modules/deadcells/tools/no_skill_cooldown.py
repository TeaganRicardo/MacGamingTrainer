"""Reset only the pinned game's ordinary, still-equipped skill after use."""

NO_SKILL_COOLDOWN_ACTION = 127
HERO_ON_ACTIVE_SKILL = 4603
_START_COOLDOWN = 14
_STOCK_START = {"dst": 9, "fun": 4635, "arg0": 6, "arg1": 11}
_STOCK_TRANSFORM_EXIT = {"cond": 26, "offset": 4}
_STOCK_RETURN = {"ret": 9}


def _shape(operation):
    return operation.op, {key: value.value for key, value in operation.df.items()}


def install_no_skill_cooldown(code, encode, enabled_global: int) -> int:
    """Use stock completion once, without calling the manager's saved-state reset."""
    function = code.fn(HERO_ON_ACTIVE_SKILL)
    if (len(function.ops) != 71 or _shape(function.ops[_START_COOLDOWN]) != ("Call2", _STOCK_START)
            or _shape(function.ops[65]) != ("JFalse", _STOCK_TRANSFORM_EXIT)
            or _shape(function.ops[-1]) != ("Ret", _STOCK_RETURN)
            or code.global_types[enabled_global].value != 7):
        raise ValueError("The native Dead Cells active-skill cooldown tail does not match.")

    # Keep the existing branch into this final return: both the transform and
    # non-transform paths arrive here, and the saved tag tells them apart.
    insertion = len(function.ops) - 1
    enabled = len(function.regs)
    limit, uses, current, skill = range(enabled + 1, enabled + 5)
    register_type = type(function.regs[0])
    original = _STOCK_START["arg0"]
    instructions = [
        ("GetGlobal", {"dst": enabled, "global": enabled_global}),
        ("JFalse", {"cond": enabled, "offset": 10}),
        ("JTrue", {"cond": 26, "offset": 9}),  # native transform-on-use tag
        ("Int", {"dst": limit, "ptr": 14}),  # 2: only equipped slots 0 and 1
        ("JUGte", {"a": 1, "b": limit, "offset": 7}),
        # The native inventory lookup refuses a consumed or replaced item.
        ("Call2", {"dst": current, "fun": 4579, "arg0": 0, "arg1": 12}),  # getActiveSkill
        ("JNotEq", {"a": current, "b": original, "offset": 5}),
        ("Field", {"dst": uses, "obj": current, "field": 6}),  # HeroActiveSkill.maxUses
        ("Int", {"dst": limit, "ptr": 13}),  # 1: match the stock single-use branch
        ("JSLt", {"a": limit, "b": uses, "offset": 2}),
        ("Field", {"dst": skill, "obj": current, "field": 4}),  # HeroActiveSkill.skill
        ("Call1", {"dst": 9, "fun": 1508, "arg0": skill}),  # OldSkill.resetCoolDown
    ]
    if (code.ints[13].value, code.ints[14].value) != (1, 2):
        raise ValueError("Dead Cells active-skill slot constants do not match.")
    function.regs.extend(register_type(kind) for kind in (7, 3, 3, function.regs[original].value, 451))
    function.ops[insertion:insertion] = [encode(op, args) for op, args in instructions]
    function.debuginfo.value[insertion:insertion] = [function.debuginfo.value[-1]] * len(instructions)
    function.nops.value = len(function.ops)
    function.nregs.value = len(function.regs)
    return code.functions.index(function)
