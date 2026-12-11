"""Exercise the same-item Legendary emitter and its native receipt boundaries."""

import sys
import unittest
from pathlib import Path
from types import SimpleNamespace as Record

from test_deadcells_head_selector import Builder as OpcodeFixture

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from equipment_legendary import emit_legendary_conversion  # noqa: E402


class Item:
    def __init__(self, *, paired=False, tags=(), form=None, affixes=("QualityUp", "PoisonDamage")):
        self.pairedItem = object() if paired else None
        self.tags = set(tags)
        self._itemData = Record(commonProps=Record(legendaryForm=form))
        self.identifier = "QuickSword"
        self.level = 9
        self.affixes = list(affixes)


class NativeLegendaryFixture(OpcodeFixture):
    def __init__(self, hero, user, *, conflict=None):
        super().__init__(None, hero, user)
        self.conflict = conflict

    def read_global(self, index, kind):
        assert kind == "String"
        return self.constant({1560: "Legendary", 1293: "Colorless", 12042: "NoAffix",
                              1150: "DualWeaponBase", 1151: "DualWeaponOffhand"}[index])

    def emit(self, opcode, **args):
        if opcode == "Ref":
            opcode = "Mov"
        if opcode == "Bool":
            return super().emit("Mov", dst=args["dst"], src=self.constant(args["value"]))
        if opcode == "New":
            return super().emit("Mov", dst=args["dst"], src=self.constant(Record()))
        return super().emit(opcode, **args)

    def none(self, method, argument):
        assert (method, argument) in ((15596, 3), (15596, 6), (15596, 7), (15596, 8), (1998, 2), (1998, 3))
        return self.constant(None)

    def read_equipment(self, inventory):
        return [self.call(100_000, inventory, self.constant(index)) for index in (0, 1)]

    def native_call(self, method, args):
        first, *rest = args
        if method == 490:
            return first.level > 0
        if method == 499:
            return rest == ["Legendary"] and "Legendary" not in first.affixes and "RustyItem" not in first.tags
        if method == 500:
            return rest[0] in first.tags
        if method == 506:
            return rest[0] in first.affixes
        if method == 531:
            return first.identifier
        if method == 472:
            return first.level
        if method == 488:
            return first.affixes.count("QualityUp")
        if method == 6750:
            return first.legendaryForm
        if method == 625:
            return False
        if method == 14:
            return 0 if first == rest[0] else 1
        if method == 100_000:
            return first[rest[0]]
        if method == 15610:
            assert rest == [4810, False]
            self.calls.append("prepare")
            return None
        if method == 15596:
            item, user, *flags = rest
            assert user is self.user and flags == [None, True, True, None, None, None]
            self.calls.append("generate")
            item.affixes = ["Legendary", "RunSpeedOnCrit", "StickyGround"]
            if self.conflict == "level":
                item.level += 1
            return self.conflict != "generate"
        if method == 15595:
            self.calls.append("finalize")
            if self.conflict != "colorless":
                rest[0].affixes.append("Colorless")
            return None
        assert method == 1998 and first is self.hero and rest == [True, None, None]
        self.calls.append("refresh")
        if self.conflict == "ownership":
            first.inventory[1] = Item()
        return None


def exercise(item, *, conflict=None):
    other = Item()
    inventory = [item, other]
    user = Record(mutations=["Wish"], achievements=[])
    hero = Record(life=10, destroyed=False, inventory=inventory, _level=Record(map=Record(seed=4810)))
    fixture = NativeLegendaryFixture(hero, user, conflict=conflict)
    outcome = fixture.constant("blocked")
    slots = [(fixture.constant(gear), fixture.constant(token)) for token, gear in enumerate(inventory)]
    emit_legendary_conversion(
        fixture, fixture.constant(Record(user=user)), fixture.constant(hero),
        fixture.constant(inventory), slots, slots[0][0], outcome,
    )
    return fixture.run(outcome)[0], fixture.calls, inventory, user


class LegendaryConversionTests(unittest.TestCase):
    def test_success_keeps_exact_item_and_runs_full_native_legendary_affix_generation(self):
        item = Item()
        result, calls, inventory, user = exercise(item)
        self.assertEqual((result, calls), ("ok", ["prepare", "generate", "finalize", "refresh"]))
        self.assertIs(inventory[0], item)
        self.assertEqual((item.level, item.affixes), (9, ["Legendary", "RunSpeedOnCrit", "StickyGround", "Colorless"]))
        self.assertEqual((user.mutations, user.achievements), (["Wish"], []))

    def test_native_ineligible_and_alternate_forms_refuse_before_generator_runs(self):
        for item in (
            Item(paired=True), Item(tags=["DualWeaponBase"]), Item(tags=["DualWeaponOffhand"]),
            Item(tags=["RustyItem"]), Item(tags=["NoAffix"]), Item(form="Pistol"), Item(affixes=["Legendary"]),
        ):
            original = item.affixes.copy()
            result, calls, _, _ = exercise(item)
            self.assertEqual((result, calls, item.affixes), ("blocked", [], original))

    def test_any_contradiction_after_stock_generation_marks_outcome_unknown(self):
        for conflict in ("generate", "level", "colorless", "ownership"):
            with self.subTest(conflict=conflict):
                result, calls, _, _ = exercise(Item(), conflict=conflict)
                self.assertEqual(result, "outcome_unknown")
                self.assertEqual(calls[:2], ["prepare", "generate"])


if __name__ == "__main__":
    unittest.main()
