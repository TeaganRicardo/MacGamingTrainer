"""Dead Cells scene traversal. All actions run in the existing live update."""

from contextlib import contextmanager

from opcode_patch import OpcodeBlock, expect, splice


@contextmanager
def _scene_entities(update, stage, name, class_global):
    """Emit one typed loop over this level's live instances."""
    entities = update.get(stage, "entities")
    end = [update.emit("JNull", reg=entities, offset=0)]
    index, length, storage = update.constant(0), update.get(entities, "length"), update.get(entities, "array")
    kind = update.read_global(class_global, "en.inter.$" + name)
    start = update.emit("Label")
    end.append(update.emit("JSGte", a=index, b=length, offset=0))
    element, entity = update.register(9), update.register("en.inter." + name)
    update.emit("GetArray", dst=element, array=storage, index=index)
    advance = [update.emit("JFalse", cond=update.call(6007, element, kind), offset=0)]  # Std.is
    update.emit("UnsafeCast", dst=entity, src=element)
    advance.append(update.emit("JTrue", cond=update.get(entity, "destroyed"), offset=0))
    advance.append(update.emit("JNotEq", a=update.get(entity, "_level"), b=stage, offset=0))
    yield entity, advance, end
    for jump in advance:
        update.jump_to(jump, len(update.instructions))
    update.emit("Incr", dst=index)
    update.jump_to(update.emit("JAlways", offset=0), start)
    for jump in end:
        update.jump_to(jump, len(update.instructions))


def move_to_exit(update, hero, stage, identifier, outcome, detail):
    update.emit("Mov", dst=outcome, src=update.literal("exit_unavailable"))
    with _scene_entities(update, stage, "Exit", 2614) as (door, advance, end):
        advance.append(update.emit("JNotEq", a=update.get(door, "destLevel"), b=identifier, offset=0))
        x, y = update.get(door, "cx"), update.get(door, "cy")
        advance.append(update.emit("JFalse", cond=update.call(815, hero, x, y), offset=0))  # isPositionEmpty
        # A grounded entity stands at (cy, yr=1). The pixel round trip
        # normalizes that to (cy+1, yr=0), inside the solid floor. Preserve
        # the exact cell we checked and the exit's local coordinates.
        xr, yr = update.register(87), update.register(87)
        update.emit("ToDyn", dst=xr, src=update.get(door, "xr"))
        update.emit("ToDyn", dst=yr, src=update.get(door, "yr"))
        update.call(831, hero)  # Entity.cancelVelocities (including knockback)
        update.call(2012, hero, x, y, xr, yr)  # Hero.setPosCase
        update.call(2151, hero)  # Hero.onTeleportation
        snap = update.register(88)
        update.emit("ToDyn", dst=snap, src=update.boolean_from(update.constant(1)))
        update.call(2858, update.get(stage, "viewport"), hero, snap)  # Viewport.track
        update.emit("Mov", dst=detail, src=identifier)
        update.emit("Mov", dst=outcome, src=update.literal("ok"))
        end.append(update.emit("JAlways", offset=0))


def activate_teleporters(update, stage):
    count = update.constant(0)
    with _scene_entities(update, stage, "Teleport", 1555) as (portal, advance, _):
        advance.append(update.emit("JTrue", cond=update.get(portal, "broken"), offset=0))
        advance.append(update.emit("JTrue", cond=update.get(portal, "opened"), offset=0))
        # Mirror Teleport.outOfGameUpdate: open maintains the level count,
        # graphics and minimap; reveal only the newly activated portal's room.
        update.call(7582, portal)
        update.call(3191, update.get(stage, "map"), update.get(portal, "cx"), update.get(portal, "cy"))
        update.emit("Incr", dst=count)
    return update.as_string(count)


def _physical_doors(function, encode, enabled):
    # Hero.activateFocus has already checked input and retained the target
    # across focus release. Resolve key switches to their actual door.
    expect(function, 23, "CallMethod", dst=2, field=97, args=[3, 0, 1])
    block = OpcodeBlock(function, encode)
    block.jump("JFalse", "stock", cond=block.global_(7, enabled))
    door = block.reg(1390)
    block.jump("JFalse", "button", cond=block.call(7, 6007, 3, block.global_(1384, 1405)))
    block.emit("UnsafeCast", dst=door, src=3)
    block.jump("JAlways", "open")
    block.mark("button")
    block.jump("JFalse", "stock", cond=block.call(7, 6007, 3, block.global_(2852, 7129)))
    button = block.reg(10906)
    block.emit("UnsafeCast", dst=button, src=3)
    block.emit("Field", dst=door, obj=button, field=130)
    block.jump("JNull", "done", reg=door)
    block.mark("open")
    block.jump("JTrue", "done", cond=block.field(7, door, 91))  # destroyed
    block.jump("JNotEq", "done", a=block.field(134, door, 25), b=block.field(134, 0, 25))
    # ElevatorDoor.onActivate calls the lift. Its own fixedUpdate only
    # keeps the gate open while the platform is docked.
    block.jump("JTrue", "stock", cond=block.call(7, 6007, door, block.global_(2745, 6020)))
    block.jump("JFalse", "stock", cond=block.field(7, door, 146))  # _closed
    unlocked = block.reg(7)
    block.emit("Bool", dst=unlocked, value=False)
    block.emit("SetField", obj=door, field=144, src=unlocked)  # locked
    # Base Door.onActivate derives opening direction from the hero and
    # runs Door.open/set_closed, including graphics and map collisions.
    block.call(0, 6944, door, 0, 1)
    block.mark("done")
    block.emit("Ret", ret=2)
    block.mark("stock")
    splice(function, 23, block.finish())


def install_door_conditions(code, encode, enabled):
    """Keep all decisions local to interaction; never sweep or unlock the map."""
    _physical_doors(code.fn(2062), encode, enabled)
    modified = [2062]
    for index in (18913, 25046):  # LockedDoor and ATDoor normally refuse focus.
        function = code.fn(index)
        expect(function, 0, "Bool", dst=2, value=False)
        block = OpcodeBlock(function, encode)
        block.jump("JFalse", "stock", cond=block.global_(7, enabled))
        block.emit("Ret", ret=block.call(7, 6942, 0, 1))  # Door.canBeActivated
        block.mark("stock")
        splice(function, 0, block.finish())
        modified.append(index)

    # Background doors use their own cinematics. Select the native success
    # branch without changing the room's puzzle, seal or challenge state.
    for index, field, dst, value in (
        (14056, 136, 2, False),  # ZDoor.canBeActivated: lockZDoor
        (14053, 136, 2, False),  # ZDoor.onFocus
        (26558, 142, 3, True),   # ConditionalZDoor.isOpen
        (16731, 145, 3, False),  # RunicZDoor.isSealed
        (19482, 141, 3, 1),      # TumulusAntichamberZDoor.state
        (26543, 144, 3, 1),      # CliffEnigmaZDoor.state
    ):
        function = code.fn(index)
        expect(function, 0, "GetThis", dst=dst, field=field)
        block = OpcodeBlock(function, encode)
        block.jump("JFalse", "stock", cond=block.global_(7, enabled))
        block.jump("JNull", "stock", reg=block.field(135, 0, 130))  # destMap
        if isinstance(value, bool):
            block.emit("Bool", dst=dst, value=value)
        else:
            expect(function, 1, "Int", dst=4, ptr=13)  # 1 = success
            block.emit("Int", dst=dst, ptr=13)
        block.mark("stock")
        splice(function, 1, block.finish())
        modified.append(index)

    # ChallengeZDoor.enter dispatches on state twice (2 = failure,
    # 1 = success). Keep checkChallengeCondition and the success callback.
    challenge = code.fn(16673)
    expect(challenge, 1, "GetThis", dst=3, field=144)
    expect(challenge, 12, "New", dst=5)
    expect(challenge, 13, "Bool", dst=6, value=True)
    block = OpcodeBlock(challenge, encode)
    block.jump("JFalse", "stock", cond=block.global_(7, enabled))
    block.emit("JNotNull", reg=block.field(135, 0, 130), offset=12 - 1)
    block.mark("stock")
    splice(challenge, 1, block.finish())
    modified.append(16673)
    return [code.functions.index(code.fn(index)) for index in modified]
