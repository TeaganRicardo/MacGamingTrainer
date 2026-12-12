"""Adjust the native biome equipment-count lottery, before enemies and gear are chosen."""

from opcode_patch import OpcodeBlock, expect, instruction, splice


def install_equipment_drop(code, encode, chance_global):
    mobs = code.fn(18965)  # level.LootGen.generateLootOnMobs
    # The earlier blueprint insertion shifts the stock draw (op 1082).
    (draw,) = [
        i for i, op in enumerate(mobs.ops)
        if op.op == "Call2" and instruction(op) == ("Call2", {"dst": 15, "fun": 15607, "arg0": 74, "arg1": 75})
        and instruction(mobs.ops[i - 15]) == ("Int", {"dst": 4, "ptr": 25})
    ]
    first = draw - 15
    if tuple(code.ints[p].value for p in (1, 13, 14, 25, 8, 15)) != (0, 1, 2, 200, 15, 3):
        raise ValueError("Dead Cells equipment lottery changed.")
    for count, (item_ptr, weight_ptr) in enumerate(((1, 25), (13, 8), (14, 15))):
        at = first + 5 * count
        expect(mobs, at - 2, "Int", dst=4, ptr=item_ptr)
        expect(mobs, at, "Int", dst=4, ptr=weight_ptr)
        expect(mobs, at + 1, "ToDyn", dst=28, src=4)
        expect(mobs, at + 2, "Call3", dst=77, fun=15603, arg0=74, arg1=27, arg2=28)
    expect(mobs, draw + 4, "JSGte", a=4, b=12, offset=220)

    # Stock remains 200:15:3. With p%, 6(100-p):5p:p gives exactly 6p of
    # 600 tickets to gear and retains the native 5:1 split for one vs two.
    # RandList.add ignores zero tickets; draw consumes one native roll as usual.
    block = OpcodeBlock(mobs, encode)
    encoded = block.global_(3, chance_global)
    weights = [block.const(3, ptr) for ptr in (25, 8, 15)]
    block.jump("JEq", "stock", a=encoded, b=block.const(3, 1))
    block.emit("Decr", dst=encoded)
    block.emit("Sub", dst=weights[0], a=block.const(3, code.add_i32(100).value), b=encoded)
    block.emit("Mul", dst=weights[0], a=weights[0], b=block.const(3, code.add_i32(6).value))
    block.emit("Mul", dst=weights[1], a=encoded, b=block.const(3, code.add_i32(5).value))
    block.emit("Mov", dst=weights[2], src=encoded)
    block.mark("stock")
    for count, register in enumerate(weights):
        mobs.ops[first + 5 * count] = encode("Mov", {"dst": 4, "src": register})
    splice(mobs, first, block.finish())
    return (code.functions.index(mobs),)
