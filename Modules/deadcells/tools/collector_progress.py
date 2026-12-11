"""Complete the selected existing Collector purchase through the stock transaction."""

from cell_investments import COLLECTOR_TRY_INVEST
from games.deadcells.runtime.fields import COLLECTOR_COMPLETE


def observe_collector(builder, operation, item_id, expected_profile, expected_menu, generation,
                      user, profile, hero, stage, outcome, detail):
    b = builder
    observation = b.literal("-")
    _, owned_profile = b.active_profile(user, hero)
    end = [b.emit("JFalse", cond=owned_profile, offset=0)]
    screen = b.frontmost_ui("ui.CollectorPanel", 3410, end)
    end.append(b.emit("JNotEq", a=screen, b=b.get(b.read_global(3410, "ui.$CollectorPanel"), "ME"), offset=0))
    npc = b.get(screen, "collectorNpc")
    end.append(b.emit("JNull", reg=npc, offset=0))
    end.append(b.emit("JNotEq", a=stage, b=b.get(npc, "_level"), offset=0))
    # Closing retains the Process briefly for its stock animation.
    controller = b.get(screen, "controller")
    end.append(b.emit("JNull", reg=controller, offset=0))
    menu = b.get(screen, "uniqId")
    listing = b.get(screen, "metaList")
    entries = b.get(listing, "entries")
    index, zero = b.get(listing, "selIndex"), b.constant(0)
    end.extend((
        b.emit("JSGte", a=zero, b=b.get(listing, "nVisibleEntries"), offset=0),
        b.emit("JSLt", a=index, b=zero, offset=0),
        b.emit("JSGte", a=index, b=b.get(entries, "length"), offset=0),
    ))
    raw = b.register(9)
    b.emit("GetArray", dst=raw, array=b.get(entries, "array"), index=index)
    row = b.register(23711)  # Native Collector MetaEntry, as used by tryInvest.
    b.emit("UnsafeCast", dst=row, src=raw)
    end.append(b.emit("JNull", reg=row, offset=0))
    end.append(b.emit("JFalse", cond=b.get(row, "visible"), offset=0))
    progress = b.get(row, "data")
    end.append(b.emit("JNull", reg=progress, offset=0))
    boxed = b.register(9)
    b.emit("ToDyn", dst=boxed, src=progress)
    found = b.call(62, b.get(profile, "itemProgress"), boxed, b.none(62, 2))  # ArrayObj.indexOf
    end.append(b.emit("JSLt", a=found, b=zero, offset=0))
    identifier = b.get(progress, "itemId")
    # tryInvest looks up by ID again. A duplicated/corrupt row is not the
    # exact record the native method would increment.
    end.append(b.emit("JNotEq", a=progress, b=b.call(5545, profile, identifier), offset=0))
    catalog = b.get(b.read_global(658, "$Data"), "item")
    item = b.register(85)  # Native CastleDB Item, including cellCost.
    b.emit("ToVirtual", dst=item, src=b.call(295, b.get(catalog, "byId"), identifier))
    end.append(b.emit("JNull", reg=item, offset=0))
    cost, invested, unlocked = b.get(item, "cellCost"), b.get(progress, "investedCells"), b.get(progress, "unlocked")
    end.append(b.emit("JSGte", a=zero, b=cost, offset=0))
    available = b.register(7)
    b.emit("Bool", dst=available, value=False)
    no_action = [
        b.emit("JTrue", cond=unlocked, offset=0),
        b.emit("JTrue", cond=b.get(controller, "manualLock"), offset=0),
        b.emit("JSLt", a=invested, b=zero, offset=0),
        b.emit("JSGte", a=invested, b=cost, offset=0),
    ]
    b.emit("Mov", dst=available, src=b.call(5569, profile, identifier))  # Stock prerequisites and DLC.
    for jump in no_action:
        b.jump_to(jump, len(b.instructions))

    publish = [b.emit("JNotEq", a=operation, b=b.constant(COLLECTOR_COMPLETE), offset=0)]
    b.emit("Mov", dst=outcome, src=b.literal("stale_profile"))
    publish.append(b.emit("JNotEq", a=generation, b=expected_profile, offset=0))
    b.emit("Mov", dst=outcome, src=b.literal("stale_scene"))
    publish.extend((
        b.emit("JNotEq", a=menu, b=expected_menu, offset=0),
        b.emit("JNotEq", a=identifier, b=item_id, offset=0),
    ))
    b.emit("Mov", dst=outcome, src=b.literal("blocked"))
    publish.append(b.emit("JFalse", cond=available, offset=0))
    # The stock method revalidates the selected row, completes the profile entry,
    # drives the native completion/reward UI, and follows the regular save lifecycle.
    # Scope is exact by ItemProgress identity and lives for this invocation only.
    empty = b.register("tool.ItemProgress")
    b.emit("Null", dst=empty)
    cells_before = b.get(hero, "cells")
    exception = b.register(9)
    trap = b.emit("Trap", exc=exception, offset=0)
    b.emit("SetGlobal", src=progress, **{"global": b.collector_completion})
    completed = b.call(COLLECTOR_TRY_INVEST, screen)
    b.emit("EndTrap", exc=1)
    b.emit("SetGlobal", src=empty, **{"global": b.collector_completion})
    done = b.emit("JAlways", offset=0)
    b.jump_to(trap, len(b.instructions))
    b.emit("SetGlobal", src=empty, **{"global": b.collector_completion})
    b.emit("Rethrow", exc=exception)
    b.jump_to(done, len(b.instructions))

    refused = b.emit("JEq", a=completed, b=zero, offset=0)
    b.emit("Mov", dst=unlocked, src=b.get(progress, "unlocked"))
    b.emit("Mov", dst=invested, src=b.get(progress, "investedCells"))
    b.emit("Bool", dst=available, value=False)
    b.emit("Mov", dst=outcome, src=b.literal("outcome_unknown"))
    publish.extend((
        b.emit("JNotEq", a=completed, b=b.constant(2), offset=0),
        b.emit("JFalse", cond=unlocked, offset=0),
        b.emit("JNotEq", a=invested, b=zero, offset=0),
        b.emit("JNotEq", a=cells_before, b=b.get(hero, "cells"), offset=0),
    ))
    b.call(14767, b.get(screen, "cellCount"))  # Stock onValidate's cell display refresh.
    b.emit("Mov", dst=detail, src=identifier)
    b.emit("Mov", dst=outcome, src=b.literal("ok"))
    for jump in (*publish, refused):
        b.jump_to(jump, len(b.instructions))

    separator = b.literal(",")
    text = b.as_string(menu)
    for value in (identifier, b.as_string(cost), b.as_string(invested), b.as_string(unlocked), b.as_string(available)):
        text = b.call(20, b.call(20, text, separator), value)
    b.emit("Mov", dst=observation, src=text)
    for jump in end:
        b.jump_to(jump, len(b.instructions))
    return observation
