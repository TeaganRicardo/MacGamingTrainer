"""Workshop generation is validated without loading an installed game."""

import json
import struct
import zlib
import sys
from pathlib import Path

import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Backend"))

from games.deadcells.workshop.archive import Pak, WorkshopError, workshop_pak  # noqa: E402
from games.deadcells.workshop import catalog, export  # noqa: E402
from games.deadcells.workshop.item_descriptions import read_item_descriptions  # noqa: E402
from games.deadcells.workshop.live_catalog import discoverable_blueprint_ids, read_live_catalog  # noqa: E402


def localization_mo(messages, order="<"):
    rows = [(source.encode(), translated.encode()) for source, translated in messages.items()]
    payload = bytearray()
    sources, translations = [], []
    for source, translated in rows:
        for string, table in ((source, sources), (translated, translations)):
            table.append(struct.pack(order + "II", len(string), 28 + 16 * len(rows) + len(payload)))
            payload += string + b"\0"
    header = struct.pack(order + "7I", 0x950412DE, 0, len(rows), 28, 28 + 8 * len(rows), 0, 0)
    return header + b"".join(sources + translations) + payload


def description_fixture_pak(items, catalogs):
    payload = bytearray()

    def entry(name, contents):
        encoded_name = name.encode()
        index = bytes((len(encoded_name),)) + encoded_name + b"\0"
        index += struct.pack("<III", len(payload), len(contents), zlib.adler32(contents))
        payload.extend(contents)
        return index

    root = b"\0\1" + struct.pack("<I", 2)
    root += entry("data.cdb", json.dumps({"sheets": [{"name": "item", "lines": items}]}).encode())
    root += b"\x04lang\1" + struct.pack("<I", len(catalogs))
    for language, text in catalogs.items():
        root += entry(f"main.{language}.mo", text if isinstance(text, bytes) else localization_mo(text))
    root += b"DATA"
    return struct.pack("<3sBII", b"PAK", 0, 12 + len(root), len(payload)) + root + payload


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

    def test_only_a_verified_pair_becomes_visible_and_never_replaces_another_export(self):
        data = {"sheets": [{"name": "hero", "lines": [{"props": {"heroLife": 123}}]}]}
        raw = workshop_pak("data.cdb", json.dumps(data).encode())
        with tempfile.TemporaryDirectory() as tmp:
            destination = Path(tmp)
            source = destination / "source.pak"
            source.write_bytes(raw)
            existing = destination / "Dead Cells Trainer existing"
            existing.mkdir()
            (existing / "res.pak").write_bytes(b"keep")
            write = Path.write_bytes

            def interrupted(path, contents):
                if path.name == "settings.json":
                    assert (path.parent / "res.pak").exists()
                    assert list(destination.glob("Dead Cells Trainer *")) == [existing]
                    raise InterruptedError("interrupted metadata write")
                return write(path, contents)

            with patch.object(Path, "write_bytes", interrupted), self.assertRaises(InterruptedError):
                export(source, destination, {"health": 2})
            assert set(destination.iterdir()) == {source, existing}

            # Even an empty, independently owned destination must not be replaced.
            collision = destination / "Dead Cells Trainer occupied"
            collision.mkdir()
            stage = destination / ".Dead Cells Trainer occupied"
            stage.mkdir()
            with patch("tempfile.mkdtemp", return_value=str(stage)), self.assertRaises(FileExistsError):
                export(source, destination, {"health": 2})
            assert set(destination.iterdir()) == {source, existing, collision}
            assert not list(collision.iterdir())
            assert source.read_bytes() == raw and (existing / "res.pak").read_bytes() == b"keep"

    def test_export_selects_gameplay_fields_and_never_writes_the_source(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        tmp_path = Path(directory.name)
        game = tmp_path / "game"
        game.mkdir()
        archive = game / "res.pak"
        data = {
            "sheets": [
                {"name": "hero", "lines": [{
                    "id": "Beheaded", "props": {"heroLife": 100, "runSpd": 0.25},
                    "skills": [
                        {"skill": "DodgeRoll", "cooldown": 0.4, "props": {"power": 0.8}},
                        {"skill": "HealFlask", "cooldown": 0.5, "props": {"power": 0.6}},
                        {"skill": "JumpBeheaded", "props": {"power": 0.4}},
                    ],
                }]},
                {
                    "name": "weapon",
                    "lines": [{"item": "TestBlade", "strikeChain": [{"power": [25, 35], "coolDown": 0.25}]}],
                },
                {
                    "name": "item",
                    "lines": [
                        {"id": "TestFlame", "group": 3, "castCD": 12, "name": "Test Flame"},
                        {"id": "TestOther", "group": 8, "castCD": 12, "name": "Test Other"},
                    ],
                },
                {"name": "difficulty", "lines": [{"goldRatio": 1, "cellDropMultiplier": 2, "fountainLockLevel": 3}]},
                {"name": "blueprintDrop", "lines": [{"chance": 0.2}]},
                {"name": "level", "lines": [{"tripleUps": 1, "doubleUps": 0}, {"tripleUps": 0, "doubleUps": 0}]},
            ]
        }
        original = workshop_pak("data.cdb", json.dumps(data).encode())
        archive.write_bytes(original)
        result = catalog(archive)
        assert {"health", "cells", "weaponDamage", "skillCooldown", "normalScrolls"} <= {
            row["id"] for row in result["rules"]
        }

        changes = {
            "health": 2.0,
            "flaskHealing": 2,
            "rollCooldown": 0.5,
            "jumpStrength": 1.5,
            "weaponDamage": 3,
            "skillCooldown": 0.5,
            "cells": 4,
            "openFountains": True,
            "blueprintDrops": 8,
            "normalScrolls": 2,
        }
        receipt = export(archive, tmp_path, changes)
        assert set(receipt["changed"]) == set(changes)
        output = Path(receipt["folder"])
        settings = json.loads((output / "settings.json").read_bytes())
        assert settings["category"] == "Gameplay"
        assert settings["visibility"] == "Private"
        sheets = {
            sheet["name"]: sheet["lines"] for sheet in json.loads(Pak(output / "res.pak").read("data.cdb"))["sheets"]
        }
        assert sheets["hero"][0]["props"] == {"heroLife": 200, "runSpd": 0.25}
        dodge, flask, jump = sheets["hero"][0]["skills"]
        assert dodge == {"skill": "DodgeRoll", "cooldown": 0.2, "props": {"power": 0.8}}
        assert flask == {"skill": "HealFlask", "cooldown": 0.5, "props": {"power": 1.0}}
        assert abs(jump["props"]["power"] - 0.6) < 1e-8
        assert sheets["weapon"][0]["strikeChain"][0]["power"] == [75, 105]
        assert [row["castCD"] for row in sheets["item"]] == [6, 12]
        assert sheets["difficulty"][0]["cellDropMultiplier"] == 8
        assert sheets["difficulty"][0]["fountainLockLevel"] == 0
        assert sheets["blueprintDrop"][0]["chance"] == 1
        assert [row["tripleUps"] for row in sheets["level"]] == [3, 0]
        assert archive.read_bytes() == original

        with self.assertRaisesRegex(WorkshopError, "Invalid"):
            export(archive, tmp_path, {"weaponDamage": float("nan")})
        with self.assertRaisesRegex(WorkshopError, "no changes"):
            export(archive, tmp_path, {"health": 1})
        with self.assertRaisesRegex(WorkshopError, "Unknown"):
            export(archive, tmp_path, {"not_a_rule": 3})
        with self.assertRaisesRegex(WorkshopError, "changes no values"):
            export(archive, tmp_path, {"health": 2, "gravity": 1.5})
        assert set(tmp_path.iterdir()) == {game, output}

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

    def test_official_item_descriptions_use_stable_ids_and_preserve_localized_text(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        archive = Path(directory.name) / "res.pak"
        archive.write_bytes(description_fixture_pak(
            [
                {"id": "FixtureBlade", "name": "Same name", "group": 4, "gameplayDesc": "BLADE \n",
                 "props": {"count": 3, "power": [5, 12], "prct": 0.2}},
                {"id": "FixtureMutation", "name": "Same name", "group": 12, "gameplayDesc": "MUTATION",
                 "commonProps": {"actcdr": 0.4, "actcdrIncPerTier": 0.11}},
                {"id": "FixtureHead", "group": 14, "ambiantDesc": "HEAD"},
                {"id": "WithoutText", "group": 5},
            ],
            {
                "en": {"BLADE": "Hit ::count:: times for ::+power:: damage.  \n\n{Critical@CC}: +::prct::%. \n",
                       "MUTATION": "Reduce skill cooldown by ::actcdr:: seconds.", "HEAD": "A tiny flame."},
                "zh": {"BLADE": "命中::count::次，每次造成::+power::点伤害。\n\n{暴击@CC}：+::prct::％。"},
            },
        ))
        descriptions = read_item_descriptions(archive)
        assert descriptions == {
            "FixtureBlade": {"en": "Hit 3 times for … damage.\n\nCritical: +20%.",
                             "zh-CN": "命中3次，每次造成…点伤害。\n\n暴击：+20％。"},
            "FixtureMutation": {"en": "Reduce skill cooldown by … seconds."},
            "FixtureHead": {"en": "A tiny flame."},
        }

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
