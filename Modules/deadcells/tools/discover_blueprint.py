"""Reveal a single explicitly chosen ordinary enemy-drop blueprint."""

from games.deadcells.runtime.fields import DISCOVERABLE_BLUEPRINTS, DISCOVERABLE_OUTFIT_BLUEPRINTS, DISCOVER_BLUEPRINT


def discover_blueprint(b, operation, ordinal, expected, generation, game, user, profile, hero, outcome, detail):
    # Ordinary status carries the list in its unused detail field. Never
    # interpret a stale command lowered to status as a discovery ordinal.
    selected = b.constant(-1)
    status = b.emit("JEq", a=operation, b=b.constant(0), offset=0)
    end = [b.emit("JNotEq", a=operation, b=b.constant(DISCOVER_BLUEPRINT), offset=0)]
    b.emit("Mov", dst=outcome, src=b.literal("stale_profile"))
    end.append(b.emit("JNotEq", a=generation, b=expected, offset=0))
    b.emit("Mov", dst=outcome, src=b.literal("blocked"))
    b.emit("Mov", dst=selected, src=ordinal)
    b.jump_to(status, len(b.instructions))
    ordinal = selected
    main, active_profile = b.active_profile(user, hero)
    end.extend((
        b.emit("JFalse", cond=active_profile, offset=0),
        b.emit("JTrue", cond=b.call(625, game), offset=0),  # Daily/scoring.
        b.emit("JTrue", cond=b.call(627, game), offset=0),  # Boss Rush.
    ))
    items = b.get(b.read_global(658, "$Data"), "item")
    by_id = b.get(items, "byId")
    listing, zero = b.constant(-1), b.constant(0)
    is_status = b.emit("JEq", a=operation, b=zero, offset=0)
    is_listing = b.emit("JNotEq", a=ordinal, b=listing, offset=0)
    b.emit("Mov", dst=outcome, src=b.literal("ok"))
    b.jump_to(is_listing, len(b.instructions))
    b.jump_to(is_status, len(b.instructions))
    comma = b.literal(",")
    row_type = 85  # Stock CastleDB Item.
    for index, identifier in enumerate(DISCOVERABLE_BLUEPRINTS):
        scan = b.emit("JEq", a=ordinal, b=listing, offset=0)
        next_row = [b.emit("JNotEq", a=ordinal, b=b.constant(index), offset=0)]
        b.jump_to(scan, len(b.instructions))
        item_id = b.literal(identifier)
        record = b.register(row_type)
        b.emit("ToVirtual", dst=record, src=b.call(295, by_id, item_id))
        next_row.append(b.emit("JNull", reg=record, offset=0))
        group = b.get(record, "group")
        if identifier in DISCOVERABLE_OUTFIT_BLUEPRINTS:
            next_row.append(b.emit("JNotEq", a=group, b=b.constant(13), offset=0))
        else:
            next_row.extend((
                b.emit("JSLt", a=group, b=b.constant(4), offset=0),
                b.emit("JSLt", a=b.constant(6), b=group, offset=0),
            ))
        next_row.extend((
            b.emit("JFalse", cond=b.get(record, "droppable"), offset=0),
            b.emit("JNotNull", reg=b.get(record, "dlc"), offset=0),
            b.emit("JSGte", a=zero, b=b.get(record, "cellCost"), offset=0),
            b.emit("JTrue", cond=b.call(5556, profile, item_id), offset=0),  # Revealed or pending in Collector.
            b.emit("JTrue", cond=b.call(5546, profile, item_id), offset=0),  # Also exclude default ownership.
            b.emit("JTrue", cond=b.call(2001, hero, item_id), offset=0),  # Actually held by this run.
        ))
        write = b.emit("JNotEq", a=ordinal, b=listing, offset=0)
        b.emit("Mov", dst=detail, src=b.call(20, b.call(20, detail, comma), item_id))
        next_row.append(b.emit("JAlways", offset=0))
        b.jump_to(write, len(b.instructions))

        records = b.get(profile, "itemProgress")
        before = b.get(records, "length")
        new = b.register(7)
        b.emit("Bool", dst=new, value=True)
        end.append(b.emit("JFalse", cond=b.call(5544, profile, item_id, new), offset=0))  # ItemMetaManager.revealItem
        b.emit("Mov", dst=outcome, src=b.literal("outcome_unknown"))
        b.emit("Incr", dst=before)
        end.append(b.emit("JNotEq", a=before, b=b.get(records, "length"), offset=0))
        saved = b.call(5545, profile, item_id)
        end.extend((
            b.emit("JTrue", cond=b.get(saved, "unlocked"), offset=0),
            b.emit("JFalse", cond=b.get(saved, "isNew"), offset=0),
            b.emit("JNotEq", a=zero, b=b.get(saved, "investedCells"), offset=0),
        ))
        # Request the stock Main update save. This is discovery, not a physical
        # delivery: no UserStats counters, currencies, rewards or inventory change.
        b.set(main, "waitToSave", new)
        b.emit("Mov", dst=detail, src=item_id)
        b.emit("Mov", dst=outcome, src=b.literal("ok"))
        end.append(b.emit("JAlways", offset=0))
        for jump in next_row:
            b.jump_to(jump, len(b.instructions))
    for jump in end:
        b.jump_to(jump, len(b.instructions))
