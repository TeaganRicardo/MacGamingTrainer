"""Execute the pinned pre-crit splice without changing the packet or downstream caps."""

from types import SimpleNamespace

from test_deadcells_free_movement import Object, Word, encode, execute, fn
from player_damage import (
    ATTACK_UPDATE_DAMAGE, ENTITY_APPLY_ATTACK, _scope_lightning, _scope_secondary, install_multiplier, install_one_hit_guard,
)


def stock():
    function = fn(ATTACK_UPDATE_DAMAGE, 310, [
        (263, "CallMethod", {"dst": 27, "field": 10, "args": [2, 0]}),
        (266, "Mov", {"dst": 10, "src": 28}),
        (268, "Mov", {"dst": 24, "src": 28}),
        (269, "Field", {"dst": 34, "obj": 0, "field": 14}),
        (270, "GetGlobal", {"dst": 35, "global": 1343}),
        (271, "JNotEq", {"a": 34, "b": 35, "offset": 2}),
        (272, "Field", {"dst": 33, "obj": 0, "field": 15}),
        (273, "JAlways", {"offset": 1}),
        (274, "Float", {"dst": 33, "ptr": 3}),
        (275, "Mul", {"dst": 28, "a": 10, "b": 33}),
        (276, "Mov", {"dst": 10, "src": 28}),
        (277, "JAlways", {"offset": 32}),
        (299, "Call3", {"dst": 13, "fun": 35960, "arg0": 0, "arg1": 10, "arg2": 27}),
        (302, "CallMethod", {"dst": 28, "field": 9, "args": [2, 0]}),
        (306, "Call3", {"dst": 13, "fun": 35960, "arg0": 0, "arg1": 11, "arg2": 27}),
    ])
    return SimpleNamespace(
        fn=lambda _: function, full_func_name=lambda _: "tool.atk.$AttackUtils.updateDamages",
        functions=[function], global_types=[Word(3)],
    )


def test_cases():
    normal, modified = stock(), stock()
    assert install_multiplier(modified, encode, 0, 100, 2) == 0
    apply = fn(ENTITY_APPLY_ATTACK, 227, [
        (179, "JAlways", {"offset": 20}),
        (180, "Call2", {"dst": 14, "fun": 854, "arg0": 0, "arg1": 13}),
        (199, "JAlways", {"offset": 7}),
        (200, "GetThis", {"dst": 14, "field": 51}),
        (208, "Sub", {"dst": 14, "a": 14, "b": 11}),
    ])
    code = SimpleNamespace(fn=lambda _: apply, full_func_name=lambda _: "Entity.applyAttackResult", functions=[apply])
    install_one_hit_guard(code, encode, 1, 2)
    assert 180 + apply.ops[179].df["offset"].value == 200
    assert 200 + apply.ops[199].df["offset"].value == len(apply.ops) - 20
    lethal = apply.ops[200:len(apply.ops) - 27]

    # Default settings must not inspect the packet or actors.
    inserted = len(modified.functions[0].ops) - len(normal.functions[0].ops)
    for baseline in (0, 100):
        regs = {10: 40, 24: 10}
        execute(modified.functions[0].ops[269:269 + inserted], 0, regs, {0: baseline}, {})
        assert (regs[10], regs[24]) == (40, 10)
    execute(lethal, 0, {}, {1: False}, {})

    team, allies = object(), object()
    level = Object({19: allies, 20: team})
    hero = Object({25: level})
    ally = Object({25: level, 118: None, 108: allies})
    summon = Object({25: level, 118: hero})
    shot = Object({25: level, 118: summon})
    trap = Object({25: level, 118: None, 128: hero})
    head = Object({25: level, 118: None, 144: Object({0: hero})})
    enemy = Object({25: level, 118: None, 108: team})

    state = {2: None}

    def hit(*, percent=200, actor=hero, owner=None, result=0, damage_type=0, target_team=team, live_hero=hero,
            mob=True, boss=False, obstruction=False, soft=False, base=40, additive=10, networking=False,
            admitted=True, secondary=False, identifier="Zombie", group=0, incoming=4, one_hit=True, proc=None):
        target = Object({25: level, 51: 40, 55: 0 if soft else -1, 56: 1, 99: obstruction, 108: target_team,
                         129: {"id": identifier, "group": group, "props": {}}})
        packet = Object({7: actor, 8: Object({0: owner}) if owner else None, 13: damage_type, 14: result, 15: 1.5})
        if proc is not None:
            packet = proc
            target = packet.fields[7]
        before = packet.fields.copy()
        globals_ = {0: percent, 1: one_hit, 2: packet if secondary else state[2],
                    429: Object({5: Object({20: live_hero})}), 397: target if mob else None,
                    341: target if boss else None, 4112: trap, 2586: head, 1343: 2}
        calls = {6007: lambda obj, kind: obj is kind,
                 1807: lambda data, tag: data is packet and tag == 20 and networking,
                 1814: lambda data: admitted and data.fields[14] <= 2}
        amounts = []
        for _ in range(2):  # A shared packet must not accumulate the multiplier.
            regs = {0: packet, 1: target, 10: base, 24: additive}
            execute(modified.functions[0].ops, 269, regs, globals_, calls)
            amounts.append(int(regs[10] + regs[24]))
        assert amounts[0] == amounts[1]
        regs = {0: target, 1: packet, 11: incoming}
        execute(lethal, 0, regs, globals_, calls)
        assert packet.fields == before
        return amounts[0], regs[11]

    # These ordinary native mobs omit isTrashMob (a summon flag).
    for name, group in (("Zombie", 0), ("Runner", 0), ("Archer", 1), ("Demon", 2)):
        assert hit(owner=hero, identifier=name, group=group) == (100, 40)
    for source in (hero, summon, shot, trap, head):
        for kind in (0, 1, 3):  # Dive, deployables and Hero-attributed native ticks have no weapon.
            assert hit(actor=source, damage_type=kind) == (100, 40)
    assert hit(percent=50) == (25, 40)
    assert hit(result=1) == (100, 40)
    assert hit(result=2) == (140, 40)
    assert hit(admitted=False)[1] == 4
    assert hit(incoming=90)[1] == 90
    assert hit(boss=True) == hit(soft=True) == (100, 4)
    for excluded in (
        {"target_team": allies}, {"actor": ally}, {"actor": enemy}, {"owner": ally}, {"actor": None},
        {"actor": Object({25: object(), 118: hero})}, {"live_hero": None}, {"mob": False},
        {"obstruction": True}, {"result": 3}, {"result": 4},
    ):
        assert hit(**excluded) == (50, 4)

    parent_damage = hit()[0]
    derived = int(parent_damage * 0.3)
    assert hit(base=derived, additive=0, networking=True)[0] == derived == 30
    assert hit(base=derived, additive=0, actor=None)[0] == 30
    assert hit(actor=None, secondary=True) == (100, 40)

    # The synchronous hit sees the anonymous packet; the outer one survives it.
    native = fn(2017, 4, [(1, "Call2", {"dst": 2, "fun": 6976, "arg0": 3, "arg1": 28})])
    _scope_secondary(native, encode, 2, 1, 2, 3, 28)
    outer, inner = object(), object()
    state[2] = outer
    observed = []
    execute(native.ops, 0, {3: inner, 28: enemy}, state, {6976: lambda *_: observed.append(state[2])})
    assert observed == [inner] and state[2] is outer

    # Hero's LightningAoe proc is self-sourced. Nested packets stay distinct;
    # even the same target hitting itself outside this call receives no boost.
    lightning = fn(2155, 13130, [
        (11836, "GetGlobal", {"dst": 30, "global": 4658}),
        (13119, "Call2", {"dst": 171, "fun": 875, "arg0": 0, "arg1": 80}),
        (13123, "Call3", {"dst": 144, "fun": 18460, "arg0": 147, "arg1": 6, "arg2": 196}),
        (13129, "Call2", {"dst": 1, "fun": 6976, "arg0": 144, "arg1": 147}),
    ])
    _scope_lightning(lightning, encode, 2)

    enemy.fields.update({51: 40, 55: -1, 56: 1, 99: False})
    bolt = Object({7: enemy, 8: None, 13: 3, 14: 0, 15: 1.5})

    def proc(packet, victim):
        assert packet is bolt and victim is enemy
        assert hit(proc=packet) == (100, 40)
        assert hit(proc=packet, percent=100, one_hit=False) == (50, 4)
        execute(native.ops, 0, {3: inner, 28: victim}, state, {6976: lambda *_: observed.append(state[2])})
        assert observed[-1] is inner and state[2] is bolt

    execute(lightning.ops, 13129, {144: bolt, 147: enemy}, state, {6976: proc})
    assert state[2] is outer and hit(proc=bolt) == (50, 4)

    shifted = stock()
    shifted.functions[0].ops[268].df["src"].value = 99
    try:
        install_multiplier(shifted, encode, 0, 100, 2)
    except ValueError:
        pass
    else:
        raise AssertionError("Changed base/additive damage seam accepted.")


if __name__ == "__main__":
    test_cases()
    print("deadcells_player_damage_ok")
