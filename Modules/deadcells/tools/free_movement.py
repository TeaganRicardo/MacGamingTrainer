"""Pinned Dead Cells flight: steer through stock physics, not around it."""

_HERO_UPDATE = 2155
_ENTITY_UPDATE = 950
_POSITION_UPDATE = 949
_PRE_PHYSICS = 3620
_WALK_ACCELERATION = 3869
_GRAVITY = 2062


def _instruction(op):
    return op.op, {key: arg.value for key, arg in op.df.items()}


def _expect(function, index, name, **args):
    if _instruction(function.ops[index]) != (name, args):
        raise ValueError(f"The pinned Dead Cells free-movement seam {function.findex.value}:{index} changed.")


def _splice(function, anchor, instructions):
    """Insert at the existing branch target; preserve every other destination."""
    length = len(instructions)
    for index, op in enumerate(function.ops):
        if op.op in ("Switch", "Trap"):
            # Neither stock Switch straddles these seams. Don't reinterpret
            # variable-length switch/trap offsets if the pinned body changes.
            offsets = ([op.df["offset"].value] if op.op == "Trap" else
                       [*(field.value for field in op.df["offsets"].value), op.df["end"].value])
            if any((index >= anchor) != (index + 1 + offset > anchor) for offset in offsets):
                raise ValueError("A native Dead Cells switch/trap crosses the movement seam.")
        offset = op.df.get("offset")
        if offset is None:
            continue
        target = index + 1 + offset.value
        offset.value += length * (int(target > anchor) - int(index >= anchor))
    function.ops[anchor:anchor] = instructions
    function.debuginfo.value[anchor:anchor] = [function.debuginfo.value[anchor]] * length
    for _, position in function.assigns:
        if position.value > anchor:
            position.value += length
    function.nops.value = len(function.ops)
    function.nregs.value = len(function.regs)


class _Block:
    """Name destinations while emitting HashLink's relative branch offsets."""

    def __init__(self, function, encode):
        self.function = function
        self.encode = encode
        self.ops = []
        self.branches = []
        self.labels = {}

    def reg(self, kind):
        regs = self.function.regs
        regs.append(type(regs[0])(kind))
        return len(regs) - 1

    def emit(self, op, **args):
        self.ops.append(self.encode(op, args))

    def jump(self, op, label, **args):
        self.branches.append((len(self.ops), label))
        self.emit(op, **args, offset=0)

    def mark(self, label):
        self.labels[label] = len(self.ops)

    def finish(self):
        for index, label in self.branches:
            self.ops[index].df["offset"].value = self.labels[label] - index - 1
        return self.ops

    def field(self, kind, obj, field):
        result = self.reg(kind)
        self.emit("Field", dst=result, obj=obj, field=field)
        return result

    def global_(self, kind, global_index):
        result = self.reg(kind)
        self.emit("GetGlobal", dst=result, **{"global": global_index})
        return result

    def call(self, kind, fun, *args):
        result = self.reg(kind)
        self.emit(f"Call{len(args)}", dst=result, fun=fun, **{f"arg{i}": v for i, v in enumerate(args)})
        return result

    def const(self, kind, ptr):
        result = self.reg(kind)
        self.emit("Int" if kind == 3 else "Float", dst=result, ptr=ptr)
        return result

    def binary(self, name, kind, left, right):
        result = self.reg(kind)
        self.emit(name, dst=result, a=left, b=right)
        return result

    def array_read(self, array, index, result, width, absent):
        size = self.field(3, array, 0)
        self.jump("JUGte", absent, a=index, b=size)
        data = self.field(14, array, 1)
        byte_index = self.binary("Shl", 3, index, width)
        self.emit("GetMem", dst=result, bytes=data, index=byte_index)


def _controllable_owner(block, stock):
    game = block.field(146, block.global_(1013, 429), 5)  # pr.Game.ME
    block.jump("JNull", stock, reg=game)
    hero = block.field(323, game, 20)  # pr.Game.hero
    block.jump("JNotEq", stock, a=hero, b=0)
    lock_scope = block.reg(111)  # nullable argument as in Hero.fixedUpdate
    block.emit("Null", dst=lock_scope)
    block.jump("JTrue", stock, cond=block.call(7, 2072, hero, lock_scope))
    return hero


def _pilot(block, enabled_global):
    block.jump("JFalse", "stock", cond=block.global_(7, enabled_global))
    return _controllable_owner(block, "stock")


def _direction(block, controller, bindings, keyboard, direction_ptr, i0, i2, answer, label):
    """Use the stock effective profile, including alternate keyboard/pad bindings."""
    action = block.const(3, direction_ptr)
    button = block.reg(3)
    block.jump("JEq", f"{label}:pad0", a=keyboard, b=i0)
    for slot, successor in ((3, 4), (4, 5), (5, "pad0"), (0, 1), (1, 2), (2, "off")):
        next_label = f"{label}:{successor}"
        block.array_read(block.field(27, bindings, slot), action, button, i2, next_label)
        if slot < 3:
            down = block.call(7, 2446, controller, button)
        else:
            block.jump("JSLt", next_label, a=button, b=i0)
            down = block.call(7, 8304, button)
        block.jump("JTrue", f"{label}:pressed", cond=down)
        block.mark(next_label)
    block.emit("Bool", dst=answer, value=False)
    block.jump("JAlways", f"{label}:done")
    block.mark(f"{label}:pressed")
    block.emit("Bool", dst=answer, value=True)
    block.mark(f"{label}:done")


def _axis(block, access, controller, bindings, keyboard, pad, direction_ptrs, vertical, i0, i2, i3, f0, f1):
    label = "y" if vertical else "x"
    negative, positive = block.reg(7), block.reg(7)
    _direction(block, controller, bindings, keyboard, direction_ptrs[0], i0, i2, negative, f"{label}-")
    _direction(block, controller, bindings, keyboard, direction_ptrs[1], i0, i2, positive, f"{label}+")
    axis = block.reg(6)
    block.emit("Mov", dst=axis, src=f0)
    block.jump("JTrue", f"{label}:negative", cond=negative)
    block.jump("JTrue", f"{label}:positive", cond=positive)
    block.jump("JEq", f"{label}:done", a=pad, b=i0)
    gamepad = block.field(334, controller, 5)
    block.jump("JNull", f"{label}:done", reg=gamepad)
    device = block.field(335, gamepad, 0)
    block.jump("JNull", f"{label}:done", reg=device)

    # Use the movement role's configured stick list and the same role deadzone
    # as the native horizontal movement query, even with sticks swapped.
    nullable = block.reg(88)
    if vertical:
        block.emit("Bool", dst=positive, value=True)
        block.emit("ToDyn", dst=nullable, src=positive)
    else:
        block.emit("Null", dst=nullable)
    sticks = block.call(27, 2431, access, nullable)
    values = block.field(33, device, 7)
    mapping = block.field(27, block.global_(685, 182), 7)
    override = block.field(87, access, 3)
    deadzone = block.reg(6)
    block.jump("JNull", f"{label}:default_deadzone", reg=override)
    block.emit("SafeCast", dst=deadzone, src=override)
    block.jump("JSLt", f"{label}:lower_deadzone", a=deadzone, b=f0)
    block.jump("JSGt", f"{label}:upper_deadzone", a=deadzone, b=f1)
    block.jump("JAlways", f"{label}:sample")
    block.mark(f"{label}:default_deadzone")
    block.emit("Field", dst=deadzone, obj=gamepad, field=2)
    block.jump("JAlways", f"{label}:sample")
    block.mark(f"{label}:lower_deadzone")
    block.emit("Mov", dst=deadzone, src=f0)
    block.jump("JAlways", f"{label}:sample")
    block.mark(f"{label}:upper_deadzone")
    block.emit("Mov", dst=deadzone, src=f1)
    block.mark(f"{label}:sample")
    threshold = block.reg(6)
    block.emit("Neg", dst=threshold, src=deadzone)
    idx, logical, physical, value = block.reg(3), block.reg(3), block.reg(3), block.reg(6)
    block.emit("Mov", dst=idx, src=i0)
    block.mark(f"{label}:loop")
    block.emit("Label")
    block.array_read(sticks, idx, logical, i2, f"{label}:done")
    block.emit("Incr", dst=idx)
    block.array_read(mapping, logical, physical, i2, f"{label}:loop")
    block.array_read(values, physical, value, i3, f"{label}:loop")
    block.jump("JSLt", f"{label}:accumulate", a=value, b=threshold)
    block.jump("JSLt", f"{label}:loop", a=value, b=deadzone)
    block.mark(f"{label}:accumulate")
    block.emit("Add", dst=axis, a=axis, b=value)
    block.jump("JAlways", f"{label}:loop")
    block.mark(f"{label}:negative")
    block.jump("JTrue", f"{label}:done", cond=positive)
    block.emit("Neg", dst=axis, src=f1)
    block.jump("JAlways", f"{label}:done")
    block.mark(f"{label}:positive")
    block.emit("Mov", dst=axis, src=f1)
    block.mark(f"{label}:done")
    return axis


def _scale_motion(block, source, percent_global, hundred_ptr, done, *, check_owner=False):
    """Scale one input-derived value; preserve the exact native path at 1.0×."""
    percent = block.global_(3, percent_global)
    hundred = block.const(3, hundred_ptr)
    block.jump("JEq", done, a=percent, b=block.const(3, 1))  # Initial globals are zero.
    block.jump("JEq", done, a=percent, b=hundred)
    if check_owner:
        _controllable_owner(block, done)
    numerator, denominator = block.reg(6), block.reg(6)
    block.emit("ToSFloat", dst=numerator, src=percent)
    block.emit("ToSFloat", dst=denominator, src=hundred)
    factor = block.binary("SDiv", 6, numerator, denominator)
    block.emit("Mul", dst=source, a=source, b=factor)


def _steer(block, enabled_global, speed_global, hundred_ptr):
    admitted = block.reg(7)
    block.emit("Bool", dst=admitted, value=False)
    hero = _pilot(block, enabled_global)
    access = block.field(331, hero, 154)
    controller = block.field(332, access, 0)
    bindings = block.call(340, 2435, controller)
    modes = block.field(3, controller, 0)
    constants = block.global_(687, 184)
    keyboard = block.binary("And", 3, modes, block.field(3, constants, 6))
    pad = block.binary("And", 3, modes, block.field(3, constants, 5))
    i0, i2, i3 = (block.const(3, ptr) for ptr in (1, 14, 15))
    f0, f1 = block.const(6, 1), block.const(6, 3)
    # Movement actions: left/right 11/13; up/down 12/10 (native direction IDs).
    x = _axis(block, access, controller, bindings, keyboard, pad, (4, 0), False, i0, i2, i3, f0, f1)
    y = _axis(block, access, controller, bindings, keyboard, pad, (10, 7), True, i0, i2, i3, f0, f1)

    options = block.field(1049, block.field(1055, block.global_(1054, 458), 5), 16)
    block.jump("JFalse", "magnitude", cond=block.field(7, options, 13))
    block.emit("Neg", dst=x, src=x)
    block.emit("Neg", dst=y, src=y)
    block.mark("magnitude")
    square = block.binary("Add", 6, block.binary("Mul", 6, x, x), block.binary("Mul", 6, y, y))
    block.jump("JSLte", "speed", a=square, b=f1)
    magnitude = block.call(6, 6298, square)
    block.emit("SDiv", dst=x, a=x, b=magnitude)
    block.emit("SDiv", dst=y, a=y, b=magnitude)
    block.mark("speed")
    speed = block.const(6, 49)  # 0.4 cells per fixed tick, before stock drag
    _scale_motion(block, speed, speed_global, hundred_ptr, "response")
    block.mark("response")
    response = block.const(6, 0)  # 0.5: approach target speed; don't erase stock momentum
    for field, direction in ((30, x), (31, y)):
        previous = block.field(6, hero, field)
        desired = block.binary("Mul", 6, direction, speed)
        difference = block.binary("Sub", 6, desired, previous)
        impulse = block.binary("Mul", 6, difference, response)
        block.emit("SetField", obj=hero, field=field, src=block.binary("Add", 6, previous, impulse))
    block.emit("Bool", dst=admitted, value=True)
    block.mark("stock")
    return admitted


def install_free_movement(code, encode, enabled_global, speed_global):
    """Return the Hero- and Entity-function serialization indices for the recipe."""
    hero, tick, position = (code.fn(i) for i in (_HERO_UPDATE, _ENTITY_UPDATE, _POSITION_UPDATE))
    if code.global_types[enabled_global].value != 7 or code.global_types[speed_global].value != 3:
        raise ValueError("Dead Cells movement needs a Bool toggle and an Int speed factor.")
    _expect(hero, _PRE_PHYSICS, "Call1", dst=1, fun=_ENTITY_UPDATE, arg0=0)
    _expect(hero, _WALK_ACCELERATION, "Add", dst=8, a=8, b=21)
    _expect(hero, _WALK_ACCELERATION + 1, "SetField", obj=0, field=30, src=8)
    _expect(tick, 254, "Call1", dst=1, fun=_POSITION_UPDATE, arg0=0)
    _expect(position, _GRAVITY, "Field", dst=25, obj=0, field=31)
    _expect(position, _GRAVITY + 1, "GetThis", dst=26, field=89)
    _expect(position, 1814, "GetThis", dst=9, field=90)
    _expect(position, 1958, "GetThis", dst=19, field=90)
    _expect(position, 3793, "GetThis", dst=33, field=90)

    hundred_ptr = code.add_i32(100).value
    flight = _Block(hero, encode)
    admitted = _steer(flight, enabled_global, speed_global, hundred_ptr)
    walking = _Block(hero, encode)
    _scale_motion(walking, 21, speed_global, hundred_ptr, "native_add", check_owner=True)
    walking.mark("native_add")
    impulse = walking.finish()
    # Native acceleration r21 already incorporates the game's movement gates
    # and multipliers. Scale that impulse, not dx, knockback or the frame clock.
    # Flight scales its target speed exactly once and skips both native writes.
    skip_walk = encode("JTrue", {"cond": admitted, "offset": len(impulse) + 2})
    _splice(hero, _WALK_ACCELERATION, [skip_walk, *impulse])
    _splice(hero, _PRE_PHYSICS, flight.finish())
    gravity = _Block(position, encode)
    _pilot(gravity, enabled_global)
    # Skip the force addition, leaving hasGravity, collision, slope/drag intact.
    gravity.emit("JAlways", offset=40)
    gravity.mark("stock")
    _splice(position, _GRAVITY, gravity.finish())
    return code.functions.index(hero), code.functions.index(position)
