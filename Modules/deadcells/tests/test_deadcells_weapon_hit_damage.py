"""Execute the pinned pre-crit splice without changing the packet or downstream caps."""

from types import SimpleNamespace

from test_deadcells_free_movement import Object, Word, encode, execute, fn
from weapon_hit_damage import ATTACK_UPDATE_DAMAGE, install_weapon_hit_damage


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
    assert install_weapon_hit_damage(modified, encode, 0, 100) == 0

    # The stock fast path reads no actor, game, weapon or target provenance.
    inserted = len(modified.functions[0].ops) - len(normal.functions[0].ops)
    for baseline in (0, 100):
        regs = {10: 40, 24: 10}
        execute(modified.functions[0].ops[269:269 + inserted], 0, regs, {0: baseline}, {})
        assert (regs[10], regs[24]) == (40, 10)
    hero, other, team, player_team = [Object({}) for _ in range(4)]
    level = Object({20: team})

    def hit(candidate, percent, result, *, target_team=team, actor=hero, owner=hero, has_weapon=True,
            current_game=True, current_hero=True, is_mob=True, trap=False, cap=1000, armor=0,
            shared_packet=False):
        target = Object({99: trap, 25: level, 108: target_team})
        weapon = Object({0: owner}) if has_weapon else None
        # DoT may be attributed to hero but carries no weapon; field 13 is the
        # native type and is not treated as a stand-in for owner provenance.
        packet = Object({7: actor, 8: weapon, 13: 0 if has_weapon else 3, 14: result, 15: 1.5})
        before = packet.fields.copy()
        mob_class = Object({})
        globals_ = {
            0: percent,
            429: Object({5: Object({20: hero if current_hero else None}) if current_game else None}),
            397: mob_class,
            1343: 2,  # Critical
        }
        amount = []
        for _ in range(2 if shared_packet else 1):
            regs = {0: packet, 1: target, 10: 40, 24: 10}
            execute(candidate.functions[0].ops, 269, regs, globals_, {6007: lambda obj, kind: (
                obj is target and kind is mob_class and is_mob
            )})
            assert packet.fields == before
            # The original post-crit cap and armor execute after the splice.
            amount.append(max(0, min(int(regs[10] + regs[24]), cap) - armor))
        assert len(set(amount)) == 1
        return amount[0]

    for result, expected in ((0, 50), (1, 50), (2, 70), (3, 50), (4, 50)):
        assert hit(normal, 100, result) == expected
        assert hit(modified, 0, result) == hit(modified, 100, result) == expected
    assert hit(modified, 50, 0) == 25
    assert hit(modified, 200, 0) == 100
    assert hit(modified, 200, 2, shared_packet=True) == 140
    assert hit(modified, 300, 2, cap=90, armor=10) == 80
    assert hit(modified, 200, 3) == hit(modified, 200, 4) == 50
    for excluded in (
        {"has_weapon": False},  # Hero-attributed DoT, item-only effects, turret/grenade.
        {"target_team": player_team}, {"actor": other}, {"owner": other},
        {"current_game": False}, {"current_hero": False}, {"is_mob": False}, {"trap": True},
    ):
        assert hit(modified, 200, 2, **excluded) == hit(normal, 100, 2, **excluded) == 70

    shifted = stock()
    shifted.functions[0].ops[268].df["src"].value = 99
    try:
        install_weapon_hit_damage(shifted, encode, 0, 100)
    except ValueError:
        pass
    else:
        raise AssertionError("Changed base/additive damage seam accepted.")


if __name__ == "__main__":
    test_cases()
    print("deadcells_weapon_hit_damage_ok")
