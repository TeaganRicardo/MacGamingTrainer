"""Read or edit the current rounds of a witnessed main-slot magazine."""

# Each class uses a finite InventItem magazine. Linked offhands, backpack
# weapons and special charge meters do not share this observation contract.
_FINITE_MAGAZINES = (
    (15735, "bow.$Blowgun"), (15738, "$BulletBlade"),
    (15742, "bow.$CloseCombatBow"), (15757, "bow.$DualBow"),
    (15763, "bow.$FastBow"), (15766, "bow.$FrostBow"), (15778, "bow.$HeavyBow"),
    (15793, "bow.$LongBow"), (15796, "bow.$MagicBow"), (15798, "bow.$MarkBow"),
    (15811, "bow.$PreciseBow"), (15831, "bow.$SonicCrossbow"), (15837, "bow.$StartBow"),
    (15844, "$ThrowingKnife"),
)


def observe_ammunition(update, weapons, item, token, hud, operation, opcode, expected, value, outcome):
    result = update.literal("-")
    other = update.emit("JNotEq", a=operation, b=update.constant(opcode), offset=0)
    update.emit("Mov", dst=outcome, src=update.literal("stale_item"))
    update.jump_to(other, len(update.instructions))
    missing = [update.emit("JNull", reg=weapons, offset=0), update.emit("JNull", reg=item, offset=0)]
    weapon = update.call(4799, weapons, item)  # HeroWeaponsManager.findItemInMain
    missing.append(update.emit("JNull", reg=weapon, offset=0))
    eligible = []
    for global_id, name in _FINITE_MAGAZINES:
        kind = f"tool.weap.{name}"
        if update.code.global_types[global_id].value != update.types[kind]:
            raise ValueError(f"The stock ammunition source for {name} changed.")
        cls = update.read_global(global_id, kind)
        eligible.append(update.emit("JTrue", cond=update.call(6007, weapon, cls), offset=0))  # Std.is
    missing.append(update.emit("JAlways", offset=0))
    for jump in eligible:
        update.jump_to(jump, len(update.instructions))

    # Same getter as the stock HUD: zero means no finite magazine in this
    # mode; perks and affixes are included in the native result.
    capacity = update.call(494, item)  # InventItem.getMaxAmmo
    missing.append(update.emit("JSGte", a=update.constant(0), b=capacity, offset=0))
    # Bind the write to the same occupied slot and native item as the
    # observation. A swap still returns the replacement's current magazine.
    read = [
        update.emit("JNotEq", a=operation, b=update.constant(opcode), offset=0),
        update.emit("JNotEq", a=token, b=expected, offset=0),
    ]
    update.emit("Mov", dst=outcome, src=update.literal("blocked"))
    read.append(update.emit("JSLt", a=value, b=update.constant(0), offset=0))
    read.append(update.emit("JSGt", a=value, b=capacity, offset=0))
    update.set(item, "ammo", value)
    no_hud = update.emit("JNull", reg=hud, offset=0)
    update.call(5318, hud, item)  # HUD.updateAmmo, as in InventItem.refillAmmo
    update.jump_to(no_hud, len(update.instructions))
    update.emit("Mov", dst=outcome, src=update.literal("ok"))
    for jump in read:
        update.jump_to(jump, len(update.instructions))
    current = update.get(item, "ammo")
    count = update.call(20, update.as_string(current), update.literal(","))
    update.emit("Mov", dst=result, src=update.call(20, count, update.as_string(capacity)))
    for jump in missing:
        update.jump_to(jump, len(update.instructions))
    return result
