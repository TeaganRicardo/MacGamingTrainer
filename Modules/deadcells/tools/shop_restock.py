"""Fill empty positions in a focused normal Dead Cells shop from its stock queue."""

from __future__ import annotations

# ShopReroll.onActivate (21432) reads this class in its stock refresh.
_SHOP_BOOTH_CLID = 65409
_STOCK_SLOTS = 3
_BOOTH_SPACING = 3


def _find_booth(update, stage, x, y):
    """Return a live ShopBooth at the exact coordinates, or null."""
    result = update.register("en.inter.ShopBooth")
    update.emit("Null", dst=result)
    class_map = update.get(stage, "entitiesByClass")
    raw = update.call(339, class_map, update.constant(_SHOP_BOOTH_CLID))  # IntMap.get
    booths = update.register("hl.types.ArrayObj")
    update.emit("SafeCast", dst=booths, src=raw)
    end = [update.emit("JNull", reg=booths, offset=0)]
    length, storage = update.get(booths, "length"), update.get(booths, "array")
    index = update.constant(0)
    candidate, element = update.register("en.inter.ShopBooth"), update.register(9)
    loop = update.emit("Label")
    end.append(update.emit("JSGte", a=index, b=length, offset=0))
    update.emit("GetArray", dst=element, array=storage, index=index)
    update.emit("UnsafeCast", dst=candidate, src=element)
    other = (
        update.emit("JTrue", cond=update.get(candidate, "destroyed"), offset=0),
        update.emit("JNotEq", a=update.get(candidate, "cx"), b=x, offset=0),
        update.emit("JNotEq", a=update.get(candidate, "cy"), b=y, offset=0),
    )
    update.emit("Mov", dst=result, src=candidate)
    end.append(update.emit("JAlways", offset=0))
    for jump in other:
        update.jump_to(jump, len(update.instructions))
    update.emit("Incr", dst=index)
    update.jump_to(update.emit("JAlways", offset=0), loop)
    for jump in end:
        update.jump_to(jump, len(update.instructions))
    return result


def restock_shop(update, shop, hero, stage, map_data, outcome, detail):
    """Use native paid stock and never replace a booth that is still present."""
    zero, one = update.constant(0), update.constant(1)
    update.emit("Mov", dst=outcome, src=update.literal("shop_restock_unavailable"))
    end = [update.emit("JNull", reg=shop, offset=0)]
    y = update.get(shop, "cy")
    room = update.call(3179, map_data, update.get(shop, "cx"), y)  # LevelMap.getRoomAt
    end.append(update.emit("JNull", reg=room, offset=0))
    hero_room = update.call(3179, map_data, update.get(hero, "cx"), update.get(hero, "cy"))
    end.append(update.emit("JNotEq", a=hero_room, b=room, offset=0))
    merchant = update.get(room, "merchant")
    end.append(update.emit("JNull", reg=merchant, offset=0))
    end.append(update.emit("JTrue", cond=update.get(merchant, "isMimic"), offset=0))
    stock = update.get(merchant, "items")
    end.append(update.emit("JNull", reg=stock, offset=0))
    slot, position, count, cursor = (
        update.constant(0),
        update.get(shop, "boothX"),
        update.constant(0),
        update.constant(0),
    )
    slot_limit, spacing = update.constant(_STOCK_SLOTS), update.constant(_BOOTH_SPACING)
    success_receipt, failed_receipt = update.literal("ok"), update.literal("outcome_unknown")
    slot_loop = update.emit("Label")
    finished = [update.emit("JSGte", a=slot, b=slot_limit, offset=0)]
    # Native stock rows belong only to this merchant's three authored positions.
    next_slot = [
        update.emit("JNotEq", a=update.call(3179, map_data, position, y), b=room, offset=0),
        update.emit("JNotNull", reg=_find_booth(update, stage, position, y), offset=0),
    ]

    row_type = update.code.fn(21433).resolve_fun(update.code).args[1].value
    raw, row = update.register(9), update.register(row_type)
    reserve_loop = update.emit("Label")
    length = update.get(stock, "length")
    finished.append(update.emit("JSGte", a=cursor, b=length, offset=0))
    update.emit("GetArray", dst=raw, array=update.get(stock, "array"), index=cursor)
    update.emit("ToVirtual", dst=row, src=raw)
    next_reserve = [
        update.emit("JNull", reg=row, offset=0),
        update.emit("JFalse", cond=update.call(21433, shop, row), offset=0),  # category eligibility
    ]
    item, price = update.get(row, "i"), update.get(row, "p")
    next_reserve.extend(
        (
            update.emit("JNull", reg=item, offset=0),
            update.emit("JSGte", a=zero, b=price, offset=0),
        )
    )

    # Transfer ownership from the native reserve to an actual paid booth.
    # From this point any partial native failure must not be retried.
    update.emit("Mov", dst=outcome, src=failed_receipt)
    update.call(57, stock, cursor, one)  # ArrayObj.splice
    remaining = update.register(3)
    update.emit("Sub", dst=remaining, a=length, b=one)
    end.append(update.emit("JNotEq", a=update.get(stock, "length"), b=remaining, offset=0))
    booth = update.register("en.inter.ShopBooth")
    update.emit("New", dst=booth)
    update.call(9544, booth, stage, position, y, item, price)  # ShopBooth constructor
    update.call(783, booth)  # Entity.init (native interaction/UI registration)
    end.extend(
        (
            update.emit("JNotEq", a=_find_booth(update, stage, position, y), b=booth, offset=0),
            update.emit("JFalse", cond=update.get(booth, "initDone"), offset=0),
            update.emit("JNotEq", a=update.get(booth, "item"), b=item, offset=0),
            update.emit("JNotEq", a=update.get(booth, "price"), b=price, offset=0),
        )
    )
    update.emit("Incr", dst=count)
    next_slot.append(update.emit("JAlways", offset=0))
    for jump in next_reserve:
        update.jump_to(jump, len(update.instructions))
    update.emit("Incr", dst=cursor)
    update.jump_to(update.emit("JAlways", offset=0), reserve_loop)
    for jump in next_slot:
        update.jump_to(jump, len(update.instructions))
    update.emit("Add", dst=position, a=position, b=spacing)
    update.emit("Incr", dst=slot)
    update.jump_to(update.emit("JAlways", offset=0), slot_loop)
    for jump in finished:
        update.jump_to(jump, len(update.instructions))
    end.append(update.emit("JEq", a=count, b=zero, offset=0))
    update.emit("Mov", dst=detail, src=update.as_string(count))
    update.emit("Mov", dst=outcome, src=success_receipt)
    for jump in end:
        update.jump_to(jump, len(update.instructions))
