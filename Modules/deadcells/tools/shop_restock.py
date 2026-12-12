"""Fill empty positions in an area’s normal Dead Cells shop from its stock queue."""

from __future__ import annotations

# ShopReroll.onActivate (21432) reads this class in its stock refresh.
_SHOP_BOOTH_CLID = 65409
_STOCK_SLOTS = 3
_BOOTH_SPACING = 3


def area_shop(b, hero, stage, cinematic, *, reroll=True):
    """Pick at dispatch time: valid focused device first, then closest by tile."""
    shop = b.register("en.inter.ShopReroll")
    b.emit("Null", dst=shop)
    zero = b.constant(0)
    end = [
        b.emit("JTrue", cond=cinematic, offset=0),
        b.emit("JSGte", a=zero, b=b.get(hero, "life"), offset=0),
    ]
    classes = b.get(stage, "entitiesByClass")
    cls = b.read_global(5176, "en.inter.$ShopReroll")
    devices = b.register("hl.types.ArrayObj")
    b.emit("SafeCast", dst=devices, src=b.call(339, classes, b.get(cls, "__clid")))
    end.append(b.emit("JNull", reg=devices, offset=0))
    if reroll:
        # onActivate enumerates this list without a null check.
        end.append(b.emit("JNull", reg=b.call(339, classes, b.constant(_SHOP_BOOTH_CLID)), offset=0))
    level_map = b.get(stage, "map")
    focused, x, y = b.get(hero, "focused"), b.get(hero, "cx"), b.get(hero, "cy")
    index, length, storage = b.constant(0), b.get(devices, "length"), b.get(devices, "array")
    best = b.constant(2147483647)
    candidate, raw = b.register("en.inter.ShopReroll"), b.register(9)
    loop = b.emit("Label")
    end.append(b.emit("JSGte", a=index, b=length, offset=0))
    b.emit("GetArray", dst=raw, array=storage, index=index)
    b.emit("Incr", dst=index)
    b.emit("UnsafeCast", dst=candidate, src=raw)

    def skip(op, **args):
        b.jump_to(b.emit(op, **args, offset=0), loop)

    skip("JTrue", cond=b.get(candidate, "destroyed"))
    skip("JFalse", cond=b.get(candidate, "initDone"))
    skip("JNotEq", a=b.get(candidate, "_level"), b=stage)
    cx, cy = b.get(candidate, "cx"), b.get(candidate, "cy")
    room = b.call(3179, level_map, cx, cy)
    skip("JNull", reg=room)
    merchant = b.get(room, "merchant")
    skip("JNull", reg=merchant)
    skip("JTrue", cond=b.get(merchant, "isMimic"))
    stock = b.get(merchant, "items")
    skip("JNull", reg=stock)
    skip("JSGte", a=zero, b=b.get(stock, "length"))
    if reroll:
        skip("JSGte", a=zero, b=b.get(candidate, "remainUses"))
        skip("JTrue", cond=b.call(340, b.get(b.get(candidate, "cd"), "fastCheck"), b.constant(622854144)))
        # Native reroll clears the existing booths before filtering its queue.
        # Retain them if this device has no category-compatible replacement.
        row_type = b.code.fn(21433).resolve_fun(b.code).args[1].value
        stock_index, stock_count, stock_storage = b.constant(0), b.get(stock, "length"), b.get(stock, "array")
        stock_raw, row = b.register(9), b.register(row_type)
        next_row = b.emit("Label")
        skip("JSGte", a=stock_index, b=stock_count)
        b.emit("GetArray", dst=stock_raw, array=stock_storage, index=stock_index)
        b.emit("Incr", dst=stock_index)
        b.emit("ToVirtual", dst=row, src=stock_raw)
        b.jump_to(b.emit("JNull", reg=row, offset=0), next_row)
        b.jump_to(b.emit("JFalse", cond=b.call(21433, candidate, row), offset=0), next_row)
    dx, dy, distance = b.register(3), b.register(3), b.register(3)
    b.emit("Sub", dst=dx, a=x, b=cx)
    b.emit("Sub", dst=dy, a=y, b=cy)
    b.emit("Mul", dst=dx, a=dx, b=dx)
    b.emit("Mul", dst=dy, a=dy, b=dy)
    b.emit("Add", dst=distance, a=dx, b=dy)
    chosen = b.emit("JEq", a=focused, b=candidate, offset=0)
    skip("JSGte", a=distance, b=best)  # stable native registration order for ties
    b.jump_to(chosen, len(b.instructions))
    b.emit("Mov", dst=shop, src=candidate)
    b.emit("Mov", dst=best, src=distance)
    b.jump_to(b.emit("JNotEq", a=focused, b=candidate, offset=0), loop)
    for jump in end:
        b.jump_to(jump, len(b.instructions))
    return shop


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
