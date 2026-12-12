"""Override the optional second food roll in LootGen, not individual kills."""

from opcode_patch import OpcodeBlock, expect, instruction, splice


def install_food_drop(code, encode, chance_global):
    mobs = code.fn(18965)  # level.LootGen.generateLootOnMobs
    # Earlier blueprint edits shift the native 5% threshold (stock op 873).
    gates = [
        i for i, op in enumerate(mobs.ops)
        if op.op == "Float" and instruction(op) == ("Float", {"dst": 43, "ptr": 76})
    ]
    if (
        len(gates) != 1 or code.floats[76].value != 0.05 or code.floats[5].value != 100.0
        or code.ints[1].value != 0 or code.global_types[chance_global].value != 3
    ):
        raise ValueError("The pinned Dead Cells extra food roll changed.")
    gate = gates[0]
    expect(mobs, gate - 1, "SDiv", dst=41, a=41, b=43)
    expect(mobs, gate + 1, "JNotLt", a=41, b=43, offset=33)
    expect(mobs, gate + 37, "Incr", dst=4)
    expect(mobs, gate + 94, "Call4", dst=65, fun=18978, arg0=0, arg1=37, arg2=38, arg3=70)

    # Keep the native roll in r41 and all room and carrier filters. The
    # first food attempt is unconditional within this generation branch.
    block = OpcodeBlock(mobs, encode)
    chance = block.global_(3, chance_global)
    block.jump("JEq", "stock", a=chance, b=block.const(3, 1))
    block.emit("Decr", dst=chance)  # 0 = stock, 1..101 = 0..100%.
    block.emit("ToSFloat", dst=43, src=chance)
    block.emit("SDiv", dst=43, a=43, b=block.const(6, 5))
    block.mark("stock")
    splice(mobs, gate + 1, block.finish())
    return (code.functions.index(mobs),)
