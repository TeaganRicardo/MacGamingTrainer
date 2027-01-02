"""Edit the saved profile through the game's own methods and request its stock save."""

from overlay_fields import BOSS_RUNES, FORGE_TIERS, PROFILE_UPGRADES


def edit_profile(b, name, value, user, profile, hero, has_infection):
    """Every refusal leaves the value unchanged, which the receipt then shows."""
    main, eligible = b.active_profile(user, hero)
    end = [b.emit("JFalse", cond=eligible, offset=0)]
    if name == "activeBossCells":
        # Custom Mode and scored runs replace the stored difficulty. Its own
        # switch also never goes above the Boss Stem Cells the player owns.
        end.extend((
            b.emit("JNotEq", a=b.call(223, user), b=b.get(user, "bossRuneActivated"), offset=0),
            b.emit("JSGt", a=value, b=b.call(222, user), offset=0),
        ))
        b.call(b.native(219, "User.br_setActivated"), user, value)
        # Malaise exists only at some difficulties; this receipt already shows the new one.
        b.emit("Mov", dst=has_infection, src=b.call(233, user))
    elif name == "bossStemCells":
        end.append(b.emit("JSGt", a=b.get(user, "bossRuneActivated"), b=value, offset=0))
        _each_level(b, profile, value, BOSS_RUNES, 5559, 5560,
                    lambda item: b.call(b.native(61, "hl.types.ArrayObj.remove"), b.get(profile, "permanentItems"), item))
    elif name in PROFILE_UPGRADES:
        relock = b.native(5548, "tool.ItemMetaManager.relockItem")
        _each_level(b, profile, value, PROFILE_UPGRADES[name], 5546,
                    b.native(5547, "tool.ItemMetaManager.unlockItem"), lambda item: b.call(relock, profile, item))
    else:
        tier = b.constant(FORGE_TIERS[name])
        invested = b.get(profile, "forgeInvestedCells")
        end.append(b.emit("JNull", reg=invested, offset=0))
        # The game never counts more cells than the tier costs; do not save more.
        stored, cost = b.register(3), b.register(3)
        b.emit("Mov", dst=stored, src=value)
        b.emit("ToInt", dst=cost, src=b.call(b.native(5576, "tool.ItemMetaManager.f_getMaxCells"), profile, tier))
        within = b.emit("JSGte", a=cost, b=stored, offset=0)
        b.emit("Mov", dst=stored, src=cost)
        b.jump_to(within, len(b.instructions))
        boxed = b.register(9)
        b.emit("ToDyn", dst=boxed, src=stored)
        b.call(b.native(338, "haxe.ds.IntMap.set"), invested, tier, boxed)
    saved = b.register(7)
    b.emit("Bool", dst=saved, value=True)
    b.set(main, "waitToSave", saved)  # Main.update consumes the stock save request.
    for jump in end:
        b.jump_to(jump, len(b.instructions))


def _each_level(b, profile, value, items, owned, add, remove):
    """Own exactly the first ``value`` items; the game counts them one by one."""
    for index, identifier in enumerate(items):
        item = b.literal(identifier)
        has = b.call(owned, profile, item)
        above = b.emit("JSGte", a=b.constant(index), b=value, offset=0)
        keep = b.emit("JTrue", cond=has, offset=0)
        b.call(add, profile, item)
        added = b.emit("JAlways", offset=0)
        b.jump_to(above, len(b.instructions))
        absent = b.emit("JFalse", cond=has, offset=0)
        remove(item)
        for jump in (keep, added, absent):
            b.jump_to(jump, len(b.instructions))
