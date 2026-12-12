"""Render hidden hostiles, loot runes and passage tiles without discovering them."""

from opcode_patch import OpcodeBlock, expect, splice


def _mobs(function, encode, enabled):
    # Entity.postUpdate has just applied stock visibility and alpha. Change
    # the display object only: Mob.reveal also wakes the ambush and changes AI.
    expect(function, 65, "Call1", dst=1, fun=904, arg0=0)
    expect(function, 66, "GetThis", dst=17, field=0)
    b = OpcodeBlock(function, encode)
    active = b.global_(7, enabled)
    b.jump("JFalse", "done", cond=active)
    b.jump("JTrue", "done", cond=b.field(7, 0, 85))  # isOutOfGame
    b.jump("JTrue", "done", cond=b.field(7, 0, 91))  # destroyed
    level = b.field(134, 0, 25)
    b.jump("JNull", "done", reg=level)
    b.jump("JNotEq", "done", a=b.field(401, 0, 108), b=b.field(401, level, 20))  # teamMob
    opaque = b.const(6, 3)
    b.jump("JTrue", "show", cond=b.field(7, 0, 161))  # hidden ambush
    b.jump("JNotLt", "done", a=b.field(6, 0, 40), b=opaque)  # invisibilityAlpha
    b.mark("show")
    sprite = b.field(185, 0, 0)
    b.emit("SetField", obj=sprite, field=10, src=opaque)
    b.call(7, 1377, sprite, active)  # h2d.Object.set_visible
    b.mark("done")
    splice(function, 66, b.finish())


def _rune(function, encode, enabled, alpha, sprite, value, *, tint=None):
    # Keep the native item/unused checks and the trigger's discovery state.
    expect(function, alpha, "SetField", obj=sprite, field=10, src=value)
    b = OpcodeBlock(function, encode)
    if tint:
        # HiddenBlock and HiddenGroundBlock also tint their rune by distance.
        # Restore that register before the native particle rolls.
        outline_end, color = tint
        expect(function, outline_end - 1, "SetField", obj=color, field=3, src=4)
        distance = b.reg(6)
        b.emit("Mov", dst=distance, src=4)
        splice(function, outline_end, [encode("Mov", {"dst": 4, "src": distance})])
    b.jump("JFalse", "stock", cond=b.global_(7, enabled))
    b.emit("Float", dst=value, ptr=3)
    if tint:
        b.emit("Float", dst=4, ptr=3)
    b.mark("stock")
    splice(function, alpha, b.finish())


def _passages(function, code, encode, tag):
    # The front wall group also holds solid terrain. Trace only the two
    # collision-filtered FakeBlackWall/SecretBlackWall draws into one level-owned
    # overlay. No per-frame map traversal and no global reference to a scene.
    expect(function, 0, "Call1", dst=1, fun=2980, arg0=0)
    expect(function, 730, "Ret", ret=1)
    for index, marker in ((21, 6596), (392, 6597)):
        expect(function, index, "GetGlobal", dst=12, **{"global": marker})

    start = OpcodeBlock(function, encode)
    layer = start.reg(298)  # h2d.Graphics; allocate only on the first matching tile
    start.emit("Null", dst=layer)
    finish = OpcodeBlock(function, encode)
    finish.jump("JNull", "done", reg=layer)
    finish.call(0, 3044, layer)  # endFill
    name = "MGT:RevealHidden"
    tag_ptr = code.add_string(name).value
    length_ptr = code.add_i32(len(name)).value
    label = finish.global_(13, tag)
    finish.jump("JNotNull", "tag", reg=label)
    raw = finish.reg(14)
    finish.emit("String", dst=raw, ptr=tag_ptr)
    finish.emit("New", dst=label)
    finish.emit("SetField", obj=label, field=0, src=raw)
    finish.emit("SetField", obj=label, field=1, src=finish.const(3, length_ptr))
    finish.emit("SetGlobal", **{"global": tag, "src": label})
    finish.mark("tag")
    finish.emit("SetField", obj=layer, field=3, src=label)
    scroller = finish.field(351, finish.field(134, 0, 17), 63)
    foreground = finish.field(3, finish.global_(1131, 493), 33)  # Const.DP_FOREGROUND_FX
    finish.call(0, 2540, scroller, layer, foreground)
    finish.mark("done")
    splice(function, 730, finish.finish())

    tint = code.add_i32(0x38E2D4).value
    for index, angle in ((725, 68), (386, 65)):
        expect(function, index, "CallN", dst=1, fun=3094, args=[62, 19, 21, 43, 48, angle, 66, 49])
        b = OpcodeBlock(function, encode)
        b.jump("JNotNull", "tile", reg=layer)
        b.emit("New", dst=layer)
        parent = b.reg(125)
        b.emit("Null", dst=parent)
        b.call(0, 3057, layer, parent)  # Graphics constructor
        color, opacity = b.reg(191), b.reg(695)
        b.emit("Ref", dst=color, src=b.const(3, tint))
        b.emit("Ref", dst=opacity, src=b.const(6, 14))
        b.call(0, 3042, layer, color, opacity)  # beginFill
        b.mark("tile")
        size = b.const(6, 23)  # 24px
        xy = []
        for coord in (15, 18):
            cell = b.reg(6)
            b.emit("ToSFloat", dst=cell, src=coord)
            xy.append(b.binary("Mul", 6, cell, size))
        reg = type(function.ops[index].df["args"].value[0])
        b.emit("CallN", dst=1, fun=3045, args=[reg(r) for r in (layer, *xy, size, size)])
        splice(function, index, b.finish())
    splice(function, 0, start.finish())


def _draw(function, encode, enabled, tag):
    # Only our layer tracks the switch. Leave all other Graphics draws alone.
    expect(function, 0, "NullCheck", reg=1)
    expect(function, 11, "Ret", ret=2)
    b = OpcodeBlock(function, encode)
    b.jump("JTrue", "draw", cond=b.global_(7, enabled))
    name = b.field(13, 0, 3)
    b.jump("JNull", "draw", reg=name)
    b.jump("JNotEq", "draw", a=name, b=b.global_(13, tag))
    b.emit("Ret", ret=2)
    b.mark("draw")
    splice(function, 0, b.finish())


def install_reveal_hidden(code, encode, enabled, tag):
    _mobs(code.fn(1088), encode, enabled)
    _rune(code.fn(24024), encode, enabled, 261, 2, 10, tint=(393, 36))  # HiddenBlock
    _rune(code.fn(24042), encode, enabled, 345, 2, 10, tint=(477, 38))  # HiddenGroundBlock
    _rune(code.fn(15247), encode, enabled, 284, 3, 6)  # SecretLever
    _rune(code.fn(19102), encode, enabled, 556, 34, 29)  # BreakableGround
    _rune(code.fn(19102), encode, enabled, 296, 34, 29)  # shaking
    _passages(code.fn(8963), code, encode, tag)
    _draw(code.fn(3048), encode, enabled, tag)
    return [code.functions.index(code.fn(i)) for i in (1088, 24024, 24042, 15247, 19102, 8963, 3048)]
