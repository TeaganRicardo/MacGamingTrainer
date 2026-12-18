"""Validate the retained Workshop archive readers with synthetic assets."""

import json
import sys
from pathlib import Path

import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Backend"))

from games.deadcells.workshop.archive import Pak, WorkshopError, workshop_pak  # noqa: E402
from games.deadcells.workshop.live_catalog import discoverable_blueprint_ids, read_live_catalog  # noqa: E402


class DeadCellsWorkshopTests(unittest.TestCase):
    def test_ranged_equipment_excludes_skill_and_reload_actions(self):
        rows = [
            {"id": "SonicCrossbow", "group": 5, "name": "Carbine", "tags": [{"tag": "Ranged"}]},
            {"id": "CrossBowOffHand", "group": 5, "name": "Reload"},
            {"id": "FireTurret", "group": 3, "name": "Turret", "tags": [{"tag": "Ranged"}]},
        ]
        data = {"sheets": [{"name": "item", "lines": rows}]}
        with tempfile.TemporaryDirectory() as tmp:
            archive = Path(tmp) / "res.pak"
            archive.write_bytes(workshop_pak("data.cdb", json.dumps(data).encode()))
            assert read_live_catalog(archive)["rangedWeapons"] == {"SonicCrossbow"}

    def test_discovery_requires_a_pinned_base_ordinary_enemy_drop(self):
        def item(identifier, **kwargs):
            return {"id": identifier, "group": 4, "droppable": True, "cellCost": 20, **kwargs}

        def drop(identifier, rarity="Common", difficulty=0):
            return {"item": identifier, "rarity": rarity, "minDifficulty": difficulty}

        def mob(*drops, **kwargs):
            return {"active": True, "group": 0, "blueprints": drops, **kwargs}

        rows = {
            "blueprintDrop": [{"id": "Common", "chance": 0.1}, {"id": "Always", "chance": 1.0}],
            "item": [
                item("IceShield"), item("Whip", dlc="Paid"), item("Anathema"), item("Tombstone"),
                item("Misericord", commonProps={"reqItem": "QuestKey"}), item("SpikedBoots"),
                item("HeavyAxe", cellCost=0), item("OilSword", group=13),
                item("MoneyShooter"), item("CupidityDagger", tags=[{"tag": "AutoUnlocked"}]),
                item("BarrelLauncher"), item("UnpinnedWeapon"),
            ],
            "mob": [
                mob(drop("IceShield"), drop("Whip"), drop("Misericord"), drop("Tombstone", "Always"),
                    drop("HeavyAxe"), drop("OilSword"), drop("MoneyShooter", difficulty=1),
                    drop("CupidityDagger"), drop("UnpinnedWeapon")),
                mob(drop("Anathema"), group=5),
                mob(drop("SpikedBoots"), active=False),
                mob(drop("BarrelLauncher"), dlc="Paid"),
            ],
        }
        assert discoverable_blueprint_ids(rows) == {"IceShield"}

    def test_outfit_discovery_requires_the_stock_body_skinnable_row(self):
        def skin_item(key, **kw):
            return {"id": key, "group": 13, "droppable": True, "cellCost": 150, **kw}

        def drop(key, rarity="Rare", difficulty=0):
            return {"item": key, "rarity": rarity, "minDifficulty": difficulty}

        rows = {
            "blueprintDrop": [{"id": "Rare", "chance": 0.004}, {"id": "Always", "chance": 1}],
            "item": [
                skin_item("GuillainThief", cellCost=1),
                skin_item("PrisonerCrossbowMan"),
                skin_item("PrisonerKamikaze", dlc="Paid"),
                skin_item("PrisonerSkeleton", tags=[{"tag": "NeedManualUnlock"}]),
                skin_item("NonPilotOutfit"), skin_item("WearableHead", group=14),
            ],
            "skin": [
                {"item": "GuillainThief", "head": False},
                {"item": "PrisonerKamikaze", "head": True},
                {"item": "PrisonerSkeleton", "head": True},
                {"item": "NonPilotOutfit", "head": True}, {"item": "WearableHead", "head": False},
            ],
            "mob": [{"active": True, "group": 0, "blueprints": [
                drop("GuillainThief"), drop("PrisonerCrossbowMan"), drop("PrisonerKamikaze"),
                drop("PrisonerSkeleton"), drop("NonPilotOutfit"), drop("WearableHead"),
            ]}],
        }
        assert discoverable_blueprint_ids(rows) == {"GuillainThief"}

        rows["skin"].append({"item": "PrisonerCrossbowMan", "head": True})
        assert discoverable_blueprint_ids(rows) == {"GuillainThief", "PrisonerCrossbowMan"}

    def test_invalid_archive_does_not_return_unverified_asset(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        tmp_path = Path(directory.name)
        archive = tmp_path / "res.pak"
        valid = workshop_pak("data.cdb", b"{}")
        archive.write_bytes(valid[:-1] + b"!")
        with self.assertRaisesRegex(WorkshopError, "checksum"):
            Pak(archive).read("data.cdb")


if __name__ == "__main__":
    unittest.main()
