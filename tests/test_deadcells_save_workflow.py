"""Synthetic Dead Cells files exercise the normal JSONL and Core Save paths."""

from __future__ import annotations

import hashlib
import json
import struct
import sys
import zlib
from dataclasses import replace
from pathlib import Path

import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Backend"))

from core.adapter import GameAdapterContext  # noqa: E402
from core.module_manifest import GameModuleManifest, SaveRootSpec  # noqa: E402
from core.protocol import JsonlRequestRouter  # noqa: E402
from games.deadcells.adapter import DeadCellsAdapter  # noqa: E402
from games.deadcells.save_container import SaveContainer, SaveFormatError  # noqa: E402
from games.deadcells.save_document import SlotCodec  # noqa: E402


def _int(number: int) -> bytes:
    return bytes((number,)) if 0 <= number < 128 else b"\x80" + struct.pack("<i", number)


def _string(value: str) -> bytes:
    encoded = value.encode()
    return _int(len(encoded) + 1) + encoded


def _hxs(schemas, data: bytes) -> bytes:
    names = bytearray()
    descriptions = bytearray()
    for index, (name, fields) in enumerate(schemas, 1):
        names += _string(name) + struct.pack(">H", index) + bytes(4)
        descriptions += _int(index) * 2
        descriptions += _int(len(fields) + 1)
        descriptions += b"".join(_string(key) for key, _ in fields)
        descriptions += _int(len(fields) + 1)
        descriptions += b"".join(kind for _, kind in fields)
    return b"\x04HXS\x01" + names + b"\0" + _int(len(descriptions)) + descriptions + data


def _save(chunks: dict[int, bytes]) -> bytes:
    flags = sum(chunks) | 64
    header = b"\xde\xad\xce\x11\x01" + bytes(40) + b"2026-01-01" + struct.pack("<I", flags)
    payload = b"".join(struct.pack("<I", len(chunk)) + chunk for _, chunk in sorted(chunks.items()))
    raw = header + zlib.compress(payload, level=1)
    return raw[:5] + hashlib.sha1(raw).digest() + raw[25:]


def slot(*, checkpoint: bool = True, opaque_game: bool = False, active_scene: bool = False) -> bytes:
    item = (
        "tool.ItemProgress",
        [("itemId", b"\x04"), ("investedCells", b"\x01"), ("isNew", b"\x03"), ("unlocked", b"\x03")],
    )
    meta = (
        "tool.ItemMetaManager",
        [("itemProgress", b"\x09\x06" + _string(item[0])), ("permanentItems", b"\x09\x04")],
    )
    user = (
        "User",
        [
            ("deathMoney", b"\x01"),
            ("deathCells", b"\x01"),
            ("bossRuneActivated", b"\x01"),
            ("itemMeta", b"\x06" + _string(meta[0])),
        ],
    )
    known_user = _int(1) + _int(450) + _int(15) + _int(0) + _int(2)
    item_data = _int(2) + _int(3) + _string("FixtureSword") + _int(-2) + b"\0\1" + _int(2) + _string("TeleportKey")
    user_data = known_user + item_data
    chunks = {1: _hxs((user, meta, item), user_data), 8: struct.pack("<d", 126.0)}
    if checkpoint:
        blade = (
            "tool.InventItem",
            [
                ("permanentId", b"\x01"),
                ("kind", b"\x07" + _string("tool.InventItemKind")),
                ("_itemLevel", b"\x01"),
                ("ammo", b"\x01"),
            ],
        )
        inventory = ("tool.Inventory", [("items", b"\x09\x06" + _string(blade[0]))])
        game_data = (
            "tool.GameData",
            [
                ("life", b"\x01"),
                ("maxLife", b"\x01"),
                ("money", b"\x01"),
                ("cells", b"\x01"),
                ("gameTimeS", b"\x02"),
                ("stopGameTime", b"\x03"),
                ("inventory", b"\x06" + _string(inventory[0])),
            ],
        )
        values = _int(4) + _int(50) + _int(100) + _int(500) + _int(9) + struct.pack("<f", 120.0) + b"\0"
        values += _int(5) + _int(2) + _int(6) + _int(9) + b"\x01" + _string("FixtureSword")
        values += _int(3) + _int(12)
        chunks[4] = _hxs((user, meta, item, game_data, inventory, blade), user_data + values)
        game_fields = [("data", b"\x06" + _string(game_data[0]))]
        if active_scene:
            game_fields.append(("scene", b"\x12"))
            values = _int(4) + _int(70) + _int(100) + _int(875) + _int(11) + struct.pack("<f", 150.0) + b"\0"
            values += _int(5) + _int(3) + _int(6) + _int(-1) + b"\x01" + _string("StartSword") + _int(3) + _int(12)
            values += _int(7) + _int(-1) + b"\x01" + _string("StartBow") + _int(2) + _int(8)
            values += b"\0fixture scene entity data\xff"
        game = ("pr.Game", game_fields)
        chunks[2] = (
            b"unrecognized checkpoint graph"
            if opaque_game
            else _hxs((game, game_data, inventory, blade), _int(8) + values)
        )
    return _save(chunks)


class DeadCellsSaveTests(unittest.TestCase):
    def test_slot_round_trip_preserves_untouched_chunks_and_patches_checkpoint_copies(self):
        codec = SlotCodec("user_0.dat")
        raw = slot()
        document = codec.decode(raw)
        assert codec.encode(document) == raw
        assert document.entries["run.life"].value == 50
        assert document.entries["item.0.investedCells"].value == -2

        edited = document.changed({"run.life": 170, "run.maxLife": 200, "run.money": 12345, "item.0.unlocked": False})
        reloaded = codec.decode(edited)
        assert reloaded.entries["run.money"].value == 12345
        assert [node.data for _, node in reloaded.entries["run.life"].binary] == [170, 170]
        assert reloaded.entries["item.0.unlocked"].value is False
        assert SaveContainer.decode(edited).chunks[8] == SaveContainer.decode(raw).chunks[8]

        with self.assertRaisesRegex(SaveFormatError, "maximum"):
            document.changed({"run.life": 101})
        with self.assertRaisesRegex(SaveFormatError, "checksum"):
            codec.decode(raw[:-1] + bytes((raw[-1] ^ 1,)))

    def test_runes_boss_cells_and_gear_mutate_together(self):
        codec = SlotCodec("user_0.dat")
        document = codec.decode(slot())
        with self.assertRaisesRegex(SaveFormatError, "absorbed"):
            document.changed({"user.bossRuneActivated": 3})
        edited = codec.decode(
            document.changed(
                {
                    "user.unlockedBossCells": 3,
                    "user.bossRuneActivated": 3,
                    "rune.LadderKey": True,
                    "rune.TeleportKey": False,
                    "gear.9._itemLevel": 8,
                    "gear.9.ammo": 25,
                }
            )
        )
        assert edited.entries["user.unlockedBossCells"].value == 3
        assert edited.entries["user.bossRuneActivated"].value == 3
        assert edited.entries["rune.LadderKey"].value is True
        assert edited.entries["rune.TeleportKey"].value is False
        assert edited.entries["gear.9._itemLevel"].native_name == "FixtureSword"
        assert [value.data for _, value in edited.entries["gear.9.ammo"].binary] == [25, 25]

    def test_unknown_checkpoint_keeps_profile_editable(self):
        codec = SlotCodec("user_0.dat")
        original = slot(opaque_game=True)
        opened = codec.decode(original)
        assert opened.warnings == ("deadcells.save.checkpointUnsupported",)
        assert "run.life" not in opened.entries
        edited = opened.changed({"user.deathCells": 37})
        assert codec.decode(edited).entries["user.deathCells"].value == 37
        assert SaveContainer.decode(edited).chunks[2] == SaveContainer.decode(original).chunks[2]

    def test_active_checkpoint_preserves_scene_and_exposes_equipment_without_a_permanent_id(self):
        codec = SlotCodec("user_0.dat")
        original = slot(active_scene=True)
        opened = codec.decode(original)
        assert opened.warnings == ()
        assert opened.entries["run.money"].value == 875
        assert "gear.9._itemLevel" not in opened.entries
        assert opened.entries["gear.slot-0._itemLevel"].native_name == "StartSword"
        assert opened.entries["gear.slot-1.ammo"].native_name == "StartBow"

        edited = opened.changed({"run.money": 3000, "gear.slot-1.ammo": 20})
        reloaded = codec.decode(edited)
        assert [node.data for _, node in reloaded.entries["run.money"].binary] == [3000, 3000]
        assert reloaded.entries["gear.slot-1.ammo"].value == 20
        assert SaveContainer.decode(edited).chunks[2].endswith(b"\0fixture scene entity data\xff")

    def test_native_settings_preserve_unknown_fields(self):
        codec = SlotCodec("dc_options.json")
        raw = b'{"assistMode":{"revealMap":false,"enemyHealth":1,"unknown":123},"keyBindings":[4,9],"showModsUI":false}'
        doc = codec.decode(raw)
        assert codec.encode(doc) == raw
        assert json.loads(doc.changed({"assist.revealMap": True, "assist.enemyHealth": 0.4, "options.showModsUI": True})) == {
            "assistMode": {"revealMap": True, "enemyHealth": 0.4, "unknown": 123},
            "keyBindings": [4, 9],
            "showModsUI": True,
        }
        custom = SlotCodec("customGameData_0.json").decode(b'{"unlimitedAmmo":false,"startingMoney":0,"other":[42]}')
        assert json.loads(custom.changed({"custom.unlimitedAmmo": True, "custom.startingMoney": 999})) == {
            "unlimitedAmmo": True,
            "startingMoney": 999,
            "other": [42],
        }

    def test_adapter_applies_only_stopped_target_through_core_recovery(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        tmp_path = Path(directory.name)
        manifest = GameModuleManifest.load(ROOT / "Backend/games/deadcells/module.json")
        context = GameAdapterContext.from_manifest(manifest, home=tmp_path)
        saves = tmp_path / "saves"
        saves.mkdir()
        initial = slot()
        path = saves / "user_0.dat"
        path.write_bytes(initial)
        (saves / "user_wrong.dat").write_bytes(b"unrelated")
        context = replace(
            context,
            save_management=replace(
                context.save_management, roots=(SaveRootSpec("local", str(saves), ("user_*.dat",)),)
            ),
        )
        running = False
        router = JsonlRequestRouter(DeadCellsAdapter(context), tmp_path / "backups", lambda: running)
        count = 0

        def request(command, **params):
            nonlocal count
            count += 1
            return router.handle({"id": str(count), "command": command, "params": params})

        try:
            sources = request("save_editor_inventory")["result"]["sources"]
            assert [row["fileName"] for row in sources] == ["user_0.dat"]
            source = {"rootId": "local", "relativePath": "user_0.dat"}
            opened = request("save_editor_open", source=source)["result"]
            workspace = {key: opened[key] for key in ("workspaceId", "baselineGeneration")}
            with self.assertLogs(level="ERROR"):
                assert not request("save_editor_stage", **workspace, entryId="run.money", operation="set", value=True)[
                    "ok"
                ]
            staged = request("save_editor_stage", **workspace, entryId="run.money", operation="set", value=1225)
            assert staged["result"]["pendingCount"] == 1
            assert path.read_bytes() == initial

            running = True
            with self.assertLogs(level="ERROR"):
                assert not request("save_editor_apply", **workspace)["ok"]
            assert path.read_bytes() == initial
            running = False

            applied = request("save_editor_apply", **workspace)["result"]
            assert applied["pendingCount"] == 0
            assert not applied["receipt"]["runtimeReloaded"]
            assert applied["baselineGeneration"] != workspace["baselineGeneration"]
            with self.assertLogs(level="ERROR"):
                assert not request("save_editor_stage", **workspace, entryId="run.money", operation="set", value=2)[
                    "ok"
                ]
            assert SlotCodec(path.name).load(path).entries["run.money"].value == 1225
            recovered = router.save_service.read_source_file(
                "local", path.name, applied["receipt"]["previousSnapshotId"]
            )[1]
            assert recovered == initial
        finally:
            router.close()


if __name__ == "__main__":
    unittest.main()
