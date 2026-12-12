"""Optional non-outfit blueprint allocation on the pinned native LootGen path."""

GENERATE_MOB_LOOT = 18965
DRAW_MOB_BLUEPRINT = 18967
PUSH_BLUEPRINT = 18968
LOOT_GEN_CONSTRUCTOR = 19029

# Pinned HashLink types and native functions used by the stock lottery.
I32, BOOL, DYNAMIC, STRING, ARRAY, RAND, RAND_FN, CARRIER = 3, 7, 9, 13, 37, 520, 304, 18037
BLUEPRINT_PICK, BLUEPRINT_LOOT, LOOT_GEN = 18042, 1436, 2808
RAND_SEED, RAND_RANDOM, RAND_ARRAY, RAND_DRAW = 3260, 3253, 3255, 15607
ARRAY_REMOVE = 61


def _shape(op):
    return op.op, {
        name: [entry.value for entry in operand.value] if isinstance(operand.value, list) else operand.value
        for name, operand in op.df.items()
    }


class _Code:
    def __init__(self, code, function, encode, register_type):
        self.code, self.function, self.encode, self.register_type = code, function, encode, register_type
        self.ops = []

    def reg(self, kind):
        result = len(self.function.regs)
        self.function.regs.append(self.register_type(kind))
        return result

    def emit(self, op, **operands):
        self.ops.append(self.encode(op, operands))
        return len(self.ops) - 1

    def target(self, *branches):
        for branch in branches:
            self.ops[branch].df["offset"].value = len(self.ops) - branch - 1

    def int(self, value):
        result = self.reg(I32)
        self.emit("Int", dst=result, ptr=self.code.add_i32(value).value)
        return result

    def read(self, index, kind):
        result = self.reg(kind)
        self.emit("GetGlobal", dst=result, **{"global": index})
        return result

    def write(self, index, value):
        self.emit("SetGlobal", src=value, **{"global": index})

    def insert(self, at, *, incoming=True):
        # Stock branches targeting the wrapped constructor return must still
        # skip generation. Other stock branches retain their old successors.
        size = len(self.ops)
        for i, op in enumerate(self.function.ops):
            if op.op == "Switch":
                offsets = [*op.df["offsets"].value, op.df["end"]]
                if any(i < at <= i + 1 + getattr(value, "value", value) for value in offsets):
                    raise ValueError("A native LootGen switch crosses the blueprint seam.")
            if "offset" not in op.df:
                continue
            relative = op.df["offset"]
            destination = i + 1 + relative.value
            moves = destination > at or (destination == at and (not incoming or i >= at))
            relative.value += (size if moves else 0) - (size if i >= at else 0)
        self.function.ops[at:at] = self.ops
        location = self.function.debuginfo.value[at]
        self.function.debuginfo.value[at:at] = [location] * size
        for _, marker in self.function.assigns or ():
            if marker.value - 1 >= at:
                marker.value += size
        self.function.nops.value = len(self.function.ops)
        self.function.nregs.value = len(self.function.regs)


def install_blueprint_drop(code, encode, probability_global, register_type):
    """Return recipe serialization indexes for the optional late bitmap-free overlay."""
    mobs, draw, push, publish = (
        code.fn(identity)
        for identity in (GENERATE_MOB_LOOT, DRAW_MOB_BLUEPRINT, PUSH_BLUEPRINT, LOOT_GEN_CONSTRUCTOR)
    )
    draw_call = ("Call3", {"dst": 5, "fun": DRAW_MOB_BLUEPRINT, "arg0": 0, "arg1": 8, "arg2": 68})
    if (
        tuple(len(f.ops) for f in (mobs, draw, push, publish)) != (1560, 285, 26, 242)
        or _shape(mobs.ops[634]) != ("StaticClosure", {"dst": 68, "fun": 32430})
        or _shape(mobs.ops[635]) != draw_call
        or _shape(mobs.ops[636]) != ("StaticClosure", {"dst": 68, "fun": 32431})
        or _shape(mobs.ops[637]) != draw_call
        or _shape(draw.ops[256]) != ("JTrue", {"cond": 10, "offset": 9})
        or _shape(draw.ops[265]) != ("Call3", {"dst": 44, "fun": 15603, "arg0": 3, "arg1": 45, "arg2": 46})
        or _shape(draw.ops[276]) != ("CallMethod", {"dst": 12, "field": 5, "args": [1, 15]})
        or _shape(draw.ops[269]) != ("ToVirtual", {"dst": 45, "src": 12})
        or _shape(draw.ops[270]) != ("JNull", {"reg": 45, "offset": 13})
        or _shape(draw.ops[283]) != ("Call3", {"dst": 8, "fun": PUSH_BLUEPRINT, "arg0": 0, "arg1": 41, "arg2": 15})
        or _shape(push.ops[15]) != ("MakeEnum", {"dst": 14, "construct": 4, "args": [2]})
        or _shape(push.ops[23]) != _shape(push.ops[15])
        or _shape(publish.ops[239]) != ("JTrue", {"cond": 9, "offset": 1})
        or _shape(publish.ops[240]) != ("Call1", {"dst": 16, "fun": 18970, "arg0": 0})
        or _shape(publish.ops[241]) != ("Ret", {"ret": 16})
        or code.global_types[probability_global].value != I32
    ):
        raise ValueError("The pinned Dead Cells optional blueprint lottery did not match.")

    def global_of(kind):
        code.global_types.append(register_type(kind))
        return len(code.global_types) - 1

    owner = global_of(LOOT_GEN)
    scoped = global_of(I32)
    capture = global_of(BOOL)
    remove_list, remove_loot = global_of(ARRAY), global_of(BLUEPRINT_LOOT)
    add_carrier, add_item = global_of(CARRIER), global_of(STRING)

    # Only the second invocation draws non-outfit blueprints. Its stock call
    # runs exactly once, even at an explicit 0% or 100%.
    b = _Code(code, mobs, encode, register_type)
    probability = b.read(probability_global, I32)
    zero = b.int(0)
    stock = b.emit("JEq", a=probability, b=zero, offset=0)
    not_capturing = b.reg(BOOL)
    b.emit("Bool", dst=not_capturing, value=False)
    previous = b.read(owner, LOOT_GEN)
    fresh = b.emit("JNull", reg=previous, offset=0)
    # An exception during stock generation can leave the prior constructor
    # unpublished. Drop its records before assigning the next exact owner.
    for index, kind in ((remove_list, ARRAY), (remove_loot, BLUEPRINT_LOOT), (add_carrier, CARRIER), (add_item, STRING)):
        empty = b.reg(kind)
        b.emit("Null", dst=empty)
        b.write(index, empty)
    b.write(capture, not_capturing)
    b.target(fresh)
    b.write(owner, 0)
    b.write(scoped, probability)
    b.ops.append(encode(*draw_call))
    b.write(scoped, zero)
    b.write(capture, not_capturing)
    done = b.emit("JAlways", offset=0)
    b.target(stock)
    b.insert(637)
    # The enabled path skips the original call already made inside the scope.
    b.ops[done].df["offset"].value = len(b.ops) - done

    # Snapshot the ticket sum before the stock null (no-drop) entry is added.
    # A native guaranteed lottery jumps over this seam and all custom handling.
    b = _Code(code, draw, encode, register_type)
    total = b.reg(I32)
    scoped_value = b.read(scoped, I32)
    skip = b.emit("JEq", a=scoped_value, b=b.int(0), offset=0)
    other_biome = b.emit("JNotEq", a=b.read(owner, LOOT_GEN), b=0, offset=0)
    b.emit("Field", dst=total, obj=3, field=0)  # RandList.totalProba
    b.target(skip, other_biome)
    b.insert(257)
    early_ops = b.ops

    b = _Code(code, draw, encode, register_type)
    probability = b.read(scoped, I32)
    zero = b.int(0)
    exits = [b.emit("JEq", a=probability, b=zero, offset=0),
             b.emit("JTrue", cond=10, offset=0),
             b.emit("JNotEq", a=b.read(owner, LOOT_GEN), b=0, offset=0)]
    exits.append(b.emit("JSGte", a=zero, b=total, offset=0))
    game_seed = b.reg(I32)
    b.emit("GetThis", dst=game_seed, field=5)  # LootGen.baseSeed
    b.emit("Xor", dst=game_seed, a=game_seed, b=b.int(0x3B9A4FA9))
    b.emit("And", dst=game_seed, a=game_seed, b=b.int(0x3FFFFFFF))
    rng, ignored = b.reg(RAND), b.reg(0)
    b.emit("New", dst=rng)
    b.emit("Call2", dst=ignored, fun=RAND_SEED, arg0=rng, arg1=game_seed)
    gate = b.reg(I32)
    b.emit("Call2", dst=gate, fun=RAND_RANDOM, arg0=rng, arg1=b.int(100))
    b.emit("Decr", dst=probability)  # Global zero is Stock, 1 is 0%, 101 is 100%.
    chosen = b.emit("JSLt", a=gate, b=probability, offset=0)

    # Loss: mark the existing stock append for removal, retaining its stock
    # effects on carrier allocation until after the whole biome is generated.
    exits.append(b.emit("JNull", reg=45, offset=0))
    suppress = b.reg(BOOL)
    b.emit("Bool", dst=suppress, value=True)
    b.write(capture, suppress)
    exits.append(b.emit("JAlways", offset=0))

    # Win: retain a stock winner. A stock miss chooses from the same positive
    # tickets with a detached RNG and does not splice the stock mob candidate map.
    b.target(chosen)
    exits.append(b.emit("JNotNull", reg=45, offset=0))
    with_no_drop = b.reg(I32)
    b.emit("Field", dst=with_no_drop, obj=3, field=0)
    b.emit("SetField", obj=3, field=0, src=total)
    draw_rng, result, candidate = b.reg(RAND_FN), b.reg(DYNAMIC), b.reg(BLUEPRINT_PICK)
    b.emit("InstanceClosure", dst=draw_rng, fun=RAND_RANDOM, obj=rng)
    b.emit("Call2", dst=result, fun=RAND_DRAW, arg0=3, arg1=draw_rng)
    b.emit("SetField", obj=3, field=0, src=with_no_drop)
    b.emit("ToVirtual", dst=candidate, src=result)
    kind, pool, dyn_pool, item, carrier = b.reg(STRING), b.reg(ARRAY), b.reg(303), b.reg(STRING), b.reg(CARRIER)
    b.emit("Field", dst=kind, obj=candidate, field=1)
    reg_args = type(draw.ops[276 + len(early_ops)].df["args"].value[0])
    b.emit("CallMethod", dst=result, field=5, args=[reg_args(1), reg_args(kind)])
    b.emit("SafeCast", dst=pool, src=result)
    b.emit("SafeCast", dst=dyn_pool, src=pool)
    b.emit("Call2", dst=result, fun=RAND_ARRAY, arg0=rng, arg1=dyn_pool)
    b.emit("ToVirtual", dst=carrier, src=result)
    exits.append(b.emit("JNull", reg=carrier, offset=0))
    b.emit("Field", dst=item, obj=candidate, field=0)
    b.write(add_carrier, carrier)
    b.write(add_item, item)
    b.target(*exits)
    # First splice is reached only on the non-guaranteed branch, and shifts this seam.
    b.insert(270 + len(early_ops))

    # Remember the exact item and whether it was on the regular or flawless list.
    # Non-scope stock callers don't write any new globals.
    for seam in (24, 16):
        b = _Code(code, push, encode, register_type)
        recording = b.read(capture, BOOL)
        skip = b.emit("JFalse", cond=recording, offset=0)
        other_biome = b.emit("JNotEq", a=b.read(owner, LOOT_GEN), b=0, offset=0)
        b.write(remove_list, 12)
        b.write(remove_loot, 14)
        b.target(skip, other_biome)
        b.insert(seam)

    # The full LootGen call has returned. Shops, cells, stock gear and scripted
    # rewards are settled, but the constructor has not published the mob lists.
    b = _Code(code, publish, encode, register_type)
    stored_owner = b.read(owner, LOOT_GEN)
    not_owned = b.emit("JNotEq", a=stored_owner, b=0, offset=0)
    stored_list = b.read(remove_list, ARRAY)
    no_removal = b.emit("JNull", reg=stored_list, offset=0)
    stored_loot = b.read(remove_loot, BLUEPRINT_LOOT)
    removed = b.reg(BOOL)
    b.emit("Call2", dst=removed, fun=ARRAY_REMOVE, arg0=stored_list, arg1=stored_loot)
    b.emit("Null", dst=stored_list)
    b.emit("Null", dst=stored_loot)
    b.write(remove_list, stored_list)
    b.write(remove_loot, stored_loot)
    b.target(no_removal)
    stored_carrier = b.read(add_carrier, CARRIER)
    no_addition = b.emit("JNull", reg=stored_carrier, offset=0)
    stored_item = b.read(add_item, STRING)
    ignored = b.reg(0)
    b.emit("Call3", dst=ignored, fun=PUSH_BLUEPRINT, arg0=0, arg1=stored_carrier, arg2=stored_item)
    b.emit("Null", dst=stored_carrier)
    b.emit("Null", dst=stored_item)
    b.write(add_carrier, stored_carrier)
    b.write(add_item, stored_item)
    b.target(no_addition)
    b.emit("Null", dst=stored_owner)
    b.write(owner, stored_owner)
    b.target(not_owned)
    b.insert(241, incoming=False)

    return [code.functions.index(function) for function in (mobs, draw, push, publish)]
