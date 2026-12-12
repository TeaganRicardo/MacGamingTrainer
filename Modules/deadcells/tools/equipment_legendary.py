"""Pinned same-item Legendary generation, without using the Wish mutation."""

LEGENDARY_AFFIX = 1560
COLORLESS_AFFIX = 1293
NO_AFFIX_TAG = 12042
DUAL_BASE_TAG = 1150
DUAL_OFFHAND_TAG = 1151

NATIVE_GENERATE_STATS = 15596
NATIVE_FINALIZE_LEGENDARY = 15595
NATIVE_REFRESH_EQUIPMENT = 1998


def emit_legendary_conversion(builder, game, hero, inventory, slots, item, outcome):
    legendary = builder.read_global(LEGENDARY_AFFIX, "String")
    colorless = builder.read_global(COLORLESS_AFFIX, "String")
    exits = [
        builder.emit("JSGte", a=builder.constant(0), b=builder.get(hero, "life"), offset=0),
        builder.emit("JTrue", cond=builder.get(hero, "destroyed"), offset=0),
        builder.emit("JNotNull", reg=builder.get(item, "pairedItem"), offset=0),
        builder.emit("JFalse", cond=builder.call(490, item), offset=0),  # hasLevels
        builder.emit("JTrue", cond=builder.call(506, item, legendary), offset=0),  # hasAffix
        builder.emit("JFalse", cond=builder.call(498, item), offset=0),  # canReceiveAffixes
    ]
    # RustyItem is Legendary's only intrinsic forbidden tag. Check it without
    # consulting old modifiers: e.g. Leech forbids Legendary but is rerolled.
    for tag in (NO_AFFIX_TAG, DUAL_BASE_TAG, DUAL_OFFHAND_TAG):
        exits.append(builder.emit("JTrue", cond=builder.call(500, item, builder.read_global(tag, "String")), offset=0))
    exits.append(builder.emit("JTrue", cond=builder.call(500, item, builder.literal("RustyItem")), offset=0))
    # The stock Wish path substitutes an entirely different item for these
    # native forms. Only support the case whose exact object can stay equipped.
    props = builder.get(builder.get(item, "_itemData"), "commonProps")
    exits.append(builder.emit("JNotNull", reg=builder.call(6750, props), offset=0))  # get_legendaryForm

    identifier = builder.call(531, item)
    level = builder.call(472, item)
    stage = builder.get(hero, "_level")
    seed = builder.get(builder.get(stage, "map"), "seed")
    user = builder.get(game, "user")
    generator = builder.register("level.ItemGen")
    builder.emit("New", dst=generator)
    builder.call(15610, generator, seed, builder.call(625, game))  # Stock Wish ItemGen constructor.

    def true_ref():
        value, reference = builder.register(7), builder.register(111)
        builder.emit("Bool", dst=value, value=True)
        builder.emit("Ref", dst=reference, src=value)
        return reference

    # Wish uses a fresh generator with these flag values; the forge witnesses
    # running generateStats on the exact equipped item and refreshing Hero.
    # Once generation begins, it replaces active affixes even on failure.
    builder.emit("Mov", dst=outcome, src=builder.literal("outcome_unknown"))
    generated = builder.call(
        NATIVE_GENERATE_STATS, generator, item, user, builder.none(NATIVE_GENERATE_STATS, 3),
        true_ref(), true_ref(), *(builder.none(NATIVE_GENERATE_STATS, index) for index in (6, 7, 8)),
    )
    exits.extend((
        builder.emit("JFalse", cond=generated, offset=0),
        builder.emit("JFalse", cond=builder.call(506, item, legendary), offset=0),
    ))
    builder.call(NATIVE_FINALIZE_LEGENDARY, generator, item)
    builder.call(
        NATIVE_REFRESH_EQUIPMENT, hero, true_ref(), builder.none(NATIVE_REFRESH_EQUIPMENT, 2),
        builder.none(NATIVE_REFRESH_EQUIPMENT, 3),
    )
    for (before, _), after in zip(slots, builder.read_equipment(inventory), strict=True):
        exits.append(builder.emit("JNotEq", a=before, b=after, offset=0))
    exits.extend((
        builder.emit("JNotEq", a=builder.call(14, identifier, builder.call(531, item)), b=builder.constant(0), offset=0),
        builder.emit("JNotEq", a=builder.call(472, item), b=level, offset=0),
        builder.emit("JNotEq", a=builder.call(488, item), b=builder.constant(0), offset=0),  # No ordinary tier remains.
        builder.emit("JFalse", cond=builder.call(506, item, legendary), offset=0),
        builder.emit("JFalse", cond=builder.call(506, item, colorless), offset=0),
    ))
    builder.emit("Mov", dst=outcome, src=builder.literal("ok"))
    for jump in exits:
        builder.jump_to(jump, len(builder.instructions))
