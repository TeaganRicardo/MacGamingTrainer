"""Scene-local visual changes using the normal Beheaded graphics lifecycle."""


def _wear_head(b, hero, stage, old, identifier, outcome, end, reg):
    # User.getCustomHeadInfo (207) resolves a customHead, not an item row.
    table = b.get(b.read_global(658, "$Data"), "customHead")
    rows = b.register("hl.types.ArrayObj")
    b.emit("SafeCast", dst=rows, src=b.get(table, "all"))
    cursor, length, storage = b.constant(0), b.get(rows, "length"), b.get(rows, "array")
    raw, row = b.register(9), b.register(b.field(old, "forcedCustomHead")[1])
    loop = b.emit("Label")
    end.append(b.emit("JSGte", a=cursor, b=length, offset=0))
    b.emit("GetArray", dst=raw, array=storage, index=cursor)
    b.emit("Incr", dst=cursor)
    b.emit("ToVirtual", dst=row, src=raw)
    b.jump_to(b.emit("JNotEq", a=b.get(row, "item"), b=identifier, offset=0), loop)

    # Mirror HeadSelector.close (26388) but use HeroHead.init's native
    # forcedCustomHead input rather than changing User.heroHeadSkin.
    b.emit("Mov", dst=outcome, src=b.literal("outcome_unknown"))
    visible = b.get(old, "heroHasHead")
    b.call(2200, old)
    head = b.register("tool.HeroHead")
    b.emit("CallMethod", dst=head, field=122, args=[reg(hero)])  # Hero.createHead
    b.set(head, "forcedCustomHead", row)
    b.set(hero, "heroHead", head)
    parent, ui = b.register(125), b.register(111)
    b.emit("Null", dst=parent)
    b.emit("Null", dst=ui)
    b.emit("CallMethod", dst=b.register(0), field=0, args=[reg(i) for i in (head, stage, parent, ui)])
    b.set(head, "heroHasHead", visible)
    end.extend((
        b.emit("JNotEq", a=b.get(head, "level"), b=stage, offset=0),
        b.emit("JNotEq", a=b.get(head, "hero"), b=hero, offset=0),
        b.emit("JNotEq", a=b.get(head, "forcedCustomHead"), b=row, offset=0),
    ))


def _wear_body(b, hero, user, sprite, identifier, outcome, end):
    # Hero.applySkin (1966) reads back User.heroSkin while rebuilding the
    # sprite, scarf, head, shader and animations. Restore it in the same
    # synchronous call frame, including on a native graphics exception.
    saved = b.get(user, "heroSkin")
    b.emit("Mov", dst=outcome, src=b.literal("outcome_unknown"))
    exception = b.register(9)
    trap = b.emit("Trap", exc=exception, offset=0)
    b.call(1966, hero, identifier)
    b.emit("EndTrap", exc=1)
    applied = b.get(user, "heroSkin")
    b.set(user, "heroSkin", saved)
    done = b.emit("JAlways", offset=0)
    b.jump_to(trap, len(b.instructions))
    b.set(user, "heroSkin", saved)
    b.emit("Rethrow", exc=exception)
    b.jump_to(done, len(b.instructions))
    rebuilt = b.get(hero, "spr")
    end.extend((
        b.emit("JNotEq", a=applied, b=identifier, offset=0),
        b.emit("JNull", reg=rebuilt, offset=0),
        b.emit("JEq", a=rebuilt, b=sprite, offset=0),
    ))
    return rebuilt


def appearance(b, hero, stage, user, operation, identifier, expected, sequence, outcome, outfit_op, head_op, reg):
    result = b.literal("-")
    sprite, head = b.get(hero, "spr"), b.get(hero, "heroHead")
    body_id, head_id = b.get(user, "heroSkin"), b.get(user, "heroHeadSkin")
    end = [
        b.emit("JTrue", cond=b.get(hero, "destroyed"), offset=0),
        b.emit("JSGte", a=b.constant(0), b=b.get(hero, "life"), offset=0),
        b.emit("JFalse", cond=b.call(6007, hero, b.read_global(4258, "en.hero.$Beheaded")), offset=0),
        *(b.emit("JNull", reg=i, offset=0) for i in (sprite, head, body_id, head_id)),
    ]
    # A new native sprite (including a native outfit change) retires the
    # temporary body. No scene transition replays the change.
    old_sprite = b.read_global(b.appearance_sprite, "libs.heaps.slib.HSprite")
    native = b.emit("JNotEq", a=old_sprite, b=sprite, offset=0)
    b.emit("Mov", dst=body_id, src=b.read_global(b.appearance_outfit, "String"))
    b.jump_to(native, len(b.instructions))
    forced = b.get(head, "forcedCustomHead")
    ordinary = b.emit("JNull", reg=forced, offset=0)
    b.emit("Mov", dst=head_id, src=b.get(forced, "item"))
    b.jump_to(ordinary, len(b.instructions))

    scene = b.get(stage, "uniqId")
    generation = b.read_global(b.appearance_generation, 3)
    changed = [
        b.emit("JNotEq", a=old_sprite, b=sprite, offset=0),
        b.emit("JNotEq", a=b.read_global(b.appearance_scene, 3), b=scene, offset=0),
        b.emit("JNotEq", a=b.read_global(b.appearance_head, "String"), b=head_id, offset=0),
    ]
    same = b.emit("JAlways", offset=0)
    for jump in changed:
        b.jump_to(jump, len(b.instructions))
    b.emit("Mov", dst=generation, src=sequence)
    b.jump_to(same, len(b.instructions))
    publish = []
    for opcode, current, error in ((outfit_op, body_id, "outfit_unavailable"), (head_op, head_id, "head_unavailable")):
        skip = b.emit("JNotEq", a=operation, b=b.constant(opcode), offset=0)
        b.emit("Mov", dst=outcome, src=b.literal(error))
        publish.extend((
            b.emit("JNotEq", a=expected, b=generation, offset=0),
            b.emit("JNull", reg=identifier, offset=0),
            b.emit("JEq", a=identifier, b=current, offset=0),
        ))
        if opcode == head_op:
            _wear_head(b, hero, stage, head, identifier, outcome, end, reg)
        else:
            rebuilt = _wear_body(b, hero, user, sprite, identifier, outcome, end)
            b.emit("Mov", dst=sprite, src=rebuilt)
        b.emit("Mov", dst=current, src=identifier)
        b.emit("Mov", dst=generation, src=sequence)
        b.emit("Mov", dst=outcome, src=b.literal("ok"))
        publish.append(b.emit("JAlways", offset=0))
        b.jump_to(skip, len(b.instructions))
    for jump in publish:
        b.jump_to(jump, len(b.instructions))
    for slot, value in ((b.appearance_sprite, sprite), (b.appearance_outfit, body_id), (b.appearance_head, head_id),
                        (b.appearance_scene, scene), (b.appearance_generation, generation)):
        b.emit("SetGlobal", src=value, **{"global": slot})
    comma = b.literal(",")
    witness = b.as_string(generation)
    for token in (comma, body_id, comma, head_id):
        witness = b.call(20, witness, token)
    b.emit("Mov", dst=result, src=witness)
    for jump in end:
        b.jump_to(jump, len(b.instructions))
    return result
