"""Exercise actual generated timing instructions with native calls at the fixture boundary."""

from types import SimpleNamespace
import unittest

from test_deadcells_free_movement import Object, Word, encode, execute, fn
from rapid_fire import install_rapid_fire


# Stock function, insertion seam, weapon register, timing register, expected factor.
CLOCKS = (
    (1896, 7, 3, 1, 2),       # cast rate (including zero cooldown and multishot)
    (35122, 5, 0, 5, 2),      # elapsed charge increment, not the accumulated value
    (36157, 184, 5, 9, 0.5),  # held repeat
    (35120, 5, 0, 3, 0.5),    # charge control lock
    (35121, 17, 0, 3, 0.5),   # bow cooldown
    (35344, 14, 0, 5, 0.5),   # FlameThrower
    (35525, 14, 0, 5, 0.5),   # Lightning
)


def fixture():
    channel = [
        (10, "Field", dict(dst=6, obj=7, field=23)),
        (11, "SafeCast", dict(dst=5, src=6)),
        (14, "Mul", dict(dst=5, a=5, b=9)),
    ]
    functions = {
        1896: fn(1896, 8, [
            (3, "Call1", dict(dst=2, fun=1831, arg0=3)),
            (6, "Mul", dict(dst=1, a=1, b=2)),
            (7, "Ret", dict(ret=1)),
        ]),
        1505: fn(1505, 57, [
            (19, "JFalse", dict(cond=4, offset=2)),
            (20, "Null", dict(dst=6)),
            (21, "Call2", dict(dst=3, fun=1507, arg0=0, arg1=6)),
            (22, "GetThis", dict(dst=7, field=44)),
            (36, "GetThis", dict(dst=2, field=24)),
            (37, "Call2", dict(dst=3, fun=2069, arg0=11, arg1=2)),
        ]),
        35122: fn(35122, 6, [
            (3, "Field", dict(dst=3, obj=0, field=22)),
            (4, "Float", dict(dst=5, ptr=3)),
            (5, "Add", dict(dst=3, a=3, b=5)),
        ]),
        36157: fn(36157, 185, [
            (176, "Field", dict(dst=9, obj=5, field=20)),
            (184, "Mul", dict(dst=9, a=9, b=26)),
        ]),
        35120: fn(35120, 6, [
            (4, "Field", dict(dst=3, obj=4, field=14)),
            (5, "Call2", dict(dst=1, fun=2069, arg0=2, arg1=3)),
        ]),
        35121: fn(35121, 18, [
            (14, "Field", dict(dst=3, obj=4, field=14)),
            (17, "Mul", dict(dst=3, a=3, b=5)),
        ]),
        35344: fn(35344, 15, channel),
        35525: fn(35525, 15, channel),
    }
    return SimpleNamespace(
        fn=functions.__getitem__, functions=list(functions.values()),
        global_types={0: Word(7), 6639: Word(13)}, floats=[Word(0.5), Word(0.0)],
    )


def shot(code, *, enabled=True, ranged=True, slot=0, stale=False, owned=True, has_game=True,
         weapon_skill=True, automatic=True, cooldown=18.0):
    slots = [None, None]
    hero = Object({155: slots})
    item = object()
    weapon = Object({0: hero if owned else object(), 1: item, 22: 11.0})
    if slot is not None:
        slots[slot] = Object(weapon.fields.copy()) if stale else weapon
    skill = Object({21: 7.0, 22: cooldown, 24: 0.3, 44: object(), 51: weapon})
    globals_ = {0: enabled, 158: 158, 429: Object({5: Object({20: hero}) if has_game else None}), 6639: "Ranged"}
    cooldowns, locks = [], []

    def start(subject, arg):
        assert subject is skill and arg is None
        cooldowns.append(subject.fields[22])
        subject.fields[21] = subject.fields[22]

    calls = {
        1507: start,
        2069: lambda owner, interval: locks.append(interval),
        6007: lambda obj, kind: weapon_skill and obj is skill and kind == 158,
        4799: lambda main, key: next((w for w in main if w and w.fields[1] is key), None),
        500: lambda obj, tag: ranged and obj is item and tag == "Ranged",
    }
    execute(code.fn(1505).ops, 19, {0: skill, 4: automatic, 11: hero}, globals_, calls)
    assert cooldowns == ([cooldown] if automatic else [])
    assert (skill.fields[22], skill.fields[24]) == (cooldown, 0.3)
    if weapon_skill:
        accelerated = enabled and ranged and slot is not None and not stale and owned and has_game
        for fid, index, owner, clock, factor in CLOCKS:
            regs = {owner: weapon, clock: 0.25}
            # Each short stock fixture ends at the instruction after the splice.
            execute(code.fn(fid).ops[:-1], index, regs, globals_, calls)
            assert regs[clock] == 0.25 * (factor if accelerated else 1), fid
        assert weapon.fields[22] == 11.0
    return skill.fields[21], locks


class RapidFireTests(unittest.TestCase):
    def test_native_clocks_change_once_and_only_for_current_ranged_weapons(self):
        code = fixture()
        assert sorted(install_rapid_fire(code, encode, 0)) == list(range(len(code.functions)))
        for slot in (0, 1):
            assert shot(code, slot=slot) == (9, [0.15])
        assert shot(code, automatic=False) == (7, [0.15])
        assert shot(code, cooldown=0) == (0, [0.15])
        for case in (
            dict(enabled=False), dict(ranged=False), dict(slot=None), dict(stale=True),
            dict(owned=False), dict(has_game=False), dict(weapon_skill=False),
        ):
            assert shot(code, **case) == (18, [0.3]), case
        assert shot(code, automatic=False, enabled=False) == (7, [0.3])
        for func in code.functions:
            assert len(func.ops) == len(func.debuginfo.value) == func.nops.value
            assert len(func.regs) == func.nregs.value

    def test_different_stock_cooldown_is_not_rewritten(self):
        code = fixture()
        code.fn(1505).ops[21].df["fun"].value = 1508
        with self.assertRaisesRegex(ValueError, "1505:21"):
            install_rapid_fire(code, encode, 0)


if __name__ == "__main__":
    unittest.main()
