"""Pinned native quality edit for an already-resolved live equipment item."""

NORMAL_QUALITY = 0
MAX_ORDINARY_QUALITY = 3
GET_UPGRADE_LEVEL = 488
LEGENDARY_AFFIX = 1560
QUALITY_UP_AFFIX = 5080


def emit_quality_change(builder, item: int, target: int) -> tuple[int, int]:
    """Return the witnessed tier (or -1) and whether a mutation was attempted."""
    answer = builder.constant(-1)
    attempted = builder.register(7)
    builder.emit("Bool", dst=attempted, value=False)
    # Unsigned comparison also rejects negative tiers.
    exits = [builder.emit("JUGte", a=target, b=builder.constant(MAX_ORDINARY_QUALITY + 1), offset=0)]
    legendary = builder.read_global(LEGENDARY_AFFIX, "String")
    exits.append(builder.emit("JTrue", cond=builder.call(506, item, legendary), offset=0))  # hasAffix
    quality = builder.read_global(QUALITY_UP_AFFIX, "String")
    current = builder.call(GET_UPGRADE_LEVEL, item)
    settled = [builder.emit("JEq", a=current, b=target, offset=0)]
    lower = builder.emit("JSGt", a=current, b=target, offset=0)

    # Native eligibility checks item tags and permits repeated QualityUp. Keep
    # the current rounds: addAffix otherwise refills ordinary ammo weapons.
    exits.append(builder.emit("JFalse", cond=builder.call(499, item, quality), offset=0))
    ammo = builder.get(item, "ammo")
    increase = builder.emit("Label")
    end_increase = builder.emit("JSGte", a=current, b=target, offset=0)
    builder.emit("Bool", dst=attempted, value=True)
    builder.call(503, item, quality, builder.none(503, 2))  # addAffix
    builder.emit("Incr", dst=current)
    builder.jump_to(builder.emit("JAlways", offset=0), increase)
    builder.jump_to(end_increase, len(builder.instructions))
    builder.set(item, "ammo", ammo)
    settled.append(builder.emit("JAlways", offset=0))

    builder.jump_to(lower, len(builder.instructions))
    decrease = builder.emit("Label")
    settled.append(builder.emit("JSLte", a=current, b=target, offset=0))
    builder.emit("Bool", dst=attempted, value=True)
    builder.call(502, item, quality)  # removeOneAffix
    builder.emit("Decr", dst=current)
    builder.jump_to(builder.emit("JAlways", offset=0), decrease)

    for branch in settled:
        builder.jump_to(branch, len(builder.instructions))
    readback = builder.call(GET_UPGRADE_LEVEL, item)
    exits.append(builder.emit("JNotEq", a=readback, b=target, offset=0))
    builder.emit("Mov", dst=answer, src=readback)
    for branch in exits:
        builder.jump_to(branch, len(builder.instructions))
    return answer, attempted
