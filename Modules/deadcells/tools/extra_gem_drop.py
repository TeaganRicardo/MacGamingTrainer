"""Add a single ordinary gem without changing the biome's native gold allocation."""

from opcode_patch import OpcodeBlock, expect, splice

_INIT_GOLD, _RANDOM_GEMS, _ADD_GEM = 19010, 19002, 19000
_BEFORE_CASH, _AFTER_CASH = 70, 676
_CARRIER, _RAND = 18037, 520
_RAND_SEED, _RANDOM = 3260, 3253


def install_extra_gem_drop(code, encode, probability_global, register_type):
    gold = code.fn(_INIT_GOLD)
    gems = code.fn(_RANDOM_GEMS)
    if len(gold.ops) != 677 or len(gems.ops) != 267 or code.global_types[probability_global].value != 3:
        raise ValueError("The pinned Dead Cells gem allocation changed.")
    # initBossLevelGold is separate. Ordinary, cursed and level-designed gems
    # have all settled here; the remaining gold budget belongs entirely to stock.
    expect(gold, 55, "Call1", dst=16, fun=_RANDOM_GEMS, arg0=0)
    expect(gold, 58, "Call1", dst=8, fun=19003, arg0=0)
    expect(gold, 67, "Call1", dst=16, fun=19007, arg0=0)
    expect(gold, 68, "Sub", dst=7, a=7, b=16)
    expect(gold, _BEFORE_CASH, "InstanceClosure", dst=17, fun=32449, obj=3)
    expect(gold, _AFTER_CASH, "Ret", ret=8)
    expect(gems, 54, "GetThis", dst=18, field=28)
    expect(gems, 70, "Field", dst=23, obj=24, field=10)
    expect(gems, 74, "Field", dst=21, obj=24, field=9)
    expect(gems, 96, "Field", dst=14, obj=26, field=9)
    expect(gems, 127, "Call3", dst=29, fun=_ADD_GEM, arg0=0, arg1=22, arg2=28)

    b = OpcodeBlock(gold, encode)
    selected = b.reg(_CARRIER)
    b.emit("Null", dst=selected)
    chance = b.global_(3, probability_global)
    one = b.const(3, code.add_i32(1).value)
    b.jump("JSLte", "cash", a=chance, b=one)  # Stock and explicit 0% do no work.
    b.emit("Decr", dst=chance)
    seed = b.reg(3)
    b.emit("GetThis", dst=seed, field=5)
    seed = b.binary("Xor", 3, seed, b.const(3, code.add_i32(0x1745EAC3).value))
    seed = b.binary("And", 3, seed, b.const(3, code.add_i32(0x3FFFFFFF).value))
    rng = b.reg(_RAND)
    b.emit("New", dst=rng)
    b.call(0, _RAND_SEED, rng, seed)
    roll = b.call(3, _RANDOM, rng, b.const(3, code.add_i32(100).value))
    b.jump("JSGte", "cash", a=roll, b=chance)

    # Reservoir sampling over randomGemOnMobs' non-shrine, empty-loot
    # candidates. Keep only a local reference, without claiming a carrier.
    mobs = b.reg(37)
    b.emit("GetThis", dst=mobs, field=28)
    length, items = b.field(3, mobs, 0), b.field(11, mobs, 1)
    zero = code.add_i32(0).value
    index, count, empty = (b.const(3, zero) for _ in range(3))
    b.mark("next")
    b.emit("Label")
    b.jump("JSGte", "cash", a=index, b=length)
    raw, carrier = b.reg(9), b.reg(_CARRIER)
    b.emit("GetArray", dst=raw, array=items, index=index)
    b.emit("Incr", dst=index)
    b.emit("ToVirtual", dst=carrier, src=raw)
    mob = b.field(6275, carrier, 0)
    b.jump("JTrue", "next", cond=b.field(7, mob, 10))
    b.jump("JNotEq", "next", a=b.field(3, b.field(37, mob, 9), 0), b=empty)
    b.emit("Incr", dst=count)
    b.jump("JNotEq", "next", a=b.call(3, _RANDOM, rng, count), b=empty)
    b.emit("Mov", dst=selected, src=carrier)
    b.jump("JAlways", "next")
    b.mark("cash")

    # Both stock exits reach this return. Cash is already on its original
    # carriers and all chest allocations are complete before attaching the gem.
    tail = OpcodeBlock(gold, encode)
    tail.jump("JNull", "done", reg=selected)
    info = tail.reg(137)
    tail.emit("GetThis", dst=info, field=4)
    group = tail.field(3, info, 9)
    ticket = tail.call(3, _RANDOM, rng, tail.const(3, code.add_i32(15).value))
    kind = tail.reg(13)
    tail.jump("JNotEq", "regular", a=group, b=tail.const(3, code.add_i32(4).value))
    # Reuse the game's group-specific gem globals and 1:10:4 weights.
    for label, start, pool in (("group4", 99, (12404, 12405, 12436)), ("regular", 112, (6491, 6514, 6511))):
        tail.mark(label)
        for i, gem in enumerate(pool):
            at = start + i * 4
            expect(gems, at, "GetGlobal", dst=28, **{"global": gem})
            expect(gems, at + 1, "Int", dst=14, ptr=(13, 7, 3)[i])
            tail.emit("GetGlobal", dst=kind, **{"global": gem})
            if i < 2:
                limit = one if i == 0 else tail.const(3, code.add_i32(11).value)
                tail.jump("JSLt", "give", a=ticket, b=limit)
        if label == "group4":
            tail.jump("JAlways", "give")
    tail.mark("give")
    tail.call(83, _ADD_GEM, 0, selected, kind)
    tail.mark("done")
    splice(gold, _AFTER_CASH, tail.finish())
    splice(gold, _BEFORE_CASH, b.finish())
    return (code.functions.index(gold),)
