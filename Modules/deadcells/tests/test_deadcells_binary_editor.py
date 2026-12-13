"""Generated format-1 slots exercise the binary codec and Core Editor dispatch."""

from __future__ import annotations

import hashlib
from pathlib import Path
import struct
import sys
import tempfile
import unittest
import zlib

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / 'Backend'))
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / 'tests'))
from save_conformance import check_bytes  # noqa: E402
from core.module_manifest import SaveManagementSpec, SaveRootSpec  # noqa: E402
from core.save_service import CoreSaveService  # noqa: E402
from games.deadcells.editor import make_settings_editor  # noqa: E402
from games.deadcells.editor.binary import SlotCodec  # noqa: E402
from games.deadcells.editor.binary.save_container import SaveContainer, SaveFormatError  # noqa: E402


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


def scalar_slot(cells):
    profile = _hxs((("User", [("deathCells", b"\x01")]),), _int(1) + _int(cells))
    return _save({1: profile, 2: b"opaque checkpoint", 8: b"\x00other", 128: b"future\xff"})


def check_scalar_edit(encoded):
    # Recompression and the signature can change. Every decompressed byte,
    # including length prefixes and opaque chunks, has a fixture-owned value.
    expected = scalar_slot(300)
    check_bytes("stable header", encoded[:5] + encoded[25:59], expected[:5] + expected[25:59])
    check_bytes("slot chunks", zlib.decompress(encoded[59:]), zlib.decompress(expected[59:]))
    assert encoded[5:25] == hashlib.sha1(encoded[:5] + bytes(20) + encoded[25:]).digest()


def slot(
    *, checkpoint: bool = True, opaque_game: bool = False, active_scene: bool = False,
    forge: tuple[tuple[int, int], ...] = (),
) -> bytes:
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
    if forge:
        meta[1].append(('forgeInvestedCells', b'\x08\x01\x01'))
    known_user = _int(1) + _int(450) + _int(15) + _int(0) + _int(2)
    item_data = _int(2) + _int(3) + _string("FixtureSword") + _int(-2) + b"\0\1" + _int(2) + _string("TeleportKey")
    if forge:
        item_data += _int(len(forge) + 1) + b"".join(_int(tier) + _int(cells) for tier, cells in forge)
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


class BinaryEditorTests(unittest.TestCase):
    def test_scalar_widens_without_rewriting_unknown_data(self):
        codec = SlotCodec("user_0.dat")
        raw = scalar_slot(17)
        baseline = codec.decode(raw)
        self.assertEqual(codec.encode(baseline.stage({})), raw)
        self.assertEqual(baseline.entries["progression.deathCells"].value, 17)
        self.assertFalse(any(key.startswith("checkpoint.") for key in baseline.entries))
        check_scalar_edit(codec.encode(baseline.stage({"progression.deathCells": 300})))

    def test_checkpoint_edit_updates_both_copies_and_preserves_scene_and_other_chunks(self):
        raw = slot(active_scene=True)
        codec = SlotCodec('user_0.dat')
        baseline = codec.decode(raw)
        self.assertEqual(codec.encode(baseline.stage({})), raw)
        self.assertEqual(baseline.entries['checkpoint.money'].value, 875)
        self.assertEqual([node.data for _, node in baseline.entries['checkpoint.money'].binary], [875, 500])
        candidate = baseline.stage({'checkpoint.money': 4321, 'checkpoint.cells': 22})
        reloaded = codec.decode(codec.encode(candidate))
        self.assertEqual([node.data for _, node in reloaded.entries['checkpoint.money'].binary], [4321, 4321])
        self.assertEqual([node.data for _, node in reloaded.entries['checkpoint.cells'].binary], [22, 22])
        self.assertEqual(reloaded.container.chunks[1], baseline.container.chunks[1])
        self.assertEqual(reloaded.container.chunks[8], baseline.container.chunks[8])
        self.assertTrue(reloaded.container.chunks[2].endswith(b'\x00fixture scene entity data\xff'))
        with self.assertRaisesRegex(SaveFormatError, 'checksum'):
            codec.decode(raw[:-1] + bytes((raw[-1] ^ 1,)))

    def test_profile_edits_preserve_an_unknown_checkpoint(self):
        codec = SlotCodec('user_0.dat')
        original = slot(opaque_game=True)
        baseline = codec.decode(original)
        self.assertFalse(any(key.startswith('checkpoint.') for key in baseline.entries))
        candidate = baseline.stage(
            {
                'progression.deathMoney': 4321,
                'progression.deathCells': 22,
                'progression.unlockedBossCells': 3,
                'progression.bossRuneActivated': 3,
            }
        )
        updated = codec.decode(codec.encode(candidate))
        self.assertEqual(updated.entries['progression.deathMoney'].value, 4321)
        self.assertEqual(updated.entries['progression.deathCells'].value, 22)
        self.assertEqual(updated.entries['progression.unlockedBossCells'].value, 3)
        self.assertEqual(updated.entries['progression.bossRuneActivated'].value, 3)
        self.assertEqual(
            [node.data for node in updated.permanent_items.data], ['TeleportKey', 'BossRune1', 'BossRune2', 'BossRune3']
        )
        self.assertEqual(updated.container.chunks[2], SaveContainer.decode(original).chunks[2])
        self.assertEqual(updated.container.chunks[4], SaveContainer.decode(original).chunks[4])
        with self.assertRaisesRegex(SaveFormatError, 'exceed absorbed'):
            baseline.stage({'progression.bossRuneActivated': 1})

    def test_progression_edits_keep_only_known_runes_existing_blueprints_and_forge_tiers(self):
        codec = SlotCodec('user_0.dat')
        baseline = codec.decode(slot(forge=((0, 17), (1, 125), (2, 41), (3, 53))))
        self.assertTrue(baseline.entries['progression.rune.TeleportKey'].value)
        self.assertFalse(baseline.entries['progression.rune.LadderKey'].value)
        self.assertNotIn('progression.forge.0', baseline.entries)
        for tier, label, cells in ((1, '+', 125), (2, '++', 41), (3, 'S', 53)):
            entry = baseline.entries[f'progression.forge.{tier}']
            self.assertEqual((entry.native_name, entry.value), (label, cells))
        self.assertEqual(baseline.entries['progression.blueprint.0.unlocked'].native_name, 'FixtureSword')
        self.assertEqual(baseline.entries['progression.blueprint.0.investedCells'].value, -2)
        updated = baseline.stage(
            {
                'progression.rune.TeleportKey': False,
                'progression.rune.LadderKey': True,
                'progression.unlockedBossCells': 1,
                'progression.blueprint.0.unlocked': False,
                'progression.blueprint.0.investedCells': 24,
                'progression.forge.1': 333,
            }
        )
        self.assertEqual([node.data for node in updated.permanent_items.data], ['LadderKey', 'BossRune1'])
        self.assertFalse(updated.entries['progression.blueprint.0.unlocked'].value)
        self.assertEqual(updated.entries['progression.blueprint.0.investedCells'].value, 24)
        self.assertEqual(updated.entries['progression.forge.1'].value, 333)
        self.assertEqual(updated.entries['progression.forge.2'].value, 41)
        self.assertEqual(updated.entries['progression.forge.3'].value, 53)
        self.assertEqual(updated.container.chunks[2], baseline.container.chunks[2])
        self.assertEqual(updated.container.chunks[4], baseline.container.chunks[4])
        for key in ('progression.forge.0', 'progression.rune.UnknownKey', 'progression.blueprint.3.unlocked'):
            with self.assertRaisesRegex(SaveFormatError, 'Unknown Dead Cells binary slot field'):
                baseline.stage({key: True})

    def test_standard_editor_binary_hot_apply_preserves_the_exact_recovery_copy(self):
        with tempfile.TemporaryDirectory(prefix='mgt-deadcells-binary-') as directory:
            base = Path(directory)
            source = base / 'user_0.dat'
            original = slot(active_scene=True, forge=((1, 125), (3, 53)))
            source.write_bytes(original)
            spec = SaveManagementSpec(
                roots=(SaveRootSpec('fixture', str(base), ('user_*.dat',)),),
                provider=None,
                hot_backup=True,
                restore_policy='hotPreferred',
                staged_restore=True,
            )
            service = CoreSaveService('deadcells', spec, base / 'data', lambda: True)
            editor = make_settings_editor(lambda: service)
            opened = editor.handle('save_editor_open')
            self.assertEqual(opened['source']['relativePath'], source.name)
            context = {key: opened[key] for key in ('workspaceId', 'baselineGeneration')}
            progression = editor.handle('save_editor_query', dict(context, domain='progression', language='zh-CN'))
            rows = {row['id']: row for row in progression['rows']}
            self.assertEqual(rows['progression.rune.LadderKey']['name'], '藤蔓符文')
            self.assertEqual(rows['progression.forge.1']['owner'], '+')
            self.assertNotIn('progression.forge.2', rows)
            self.assertEqual(rows['progression.forge.3']['owner'], 'S')
            self.assertEqual(rows['progression.blueprint.0.unlocked']['owner'], 'FixtureSword')
            listed = editor.handle('save_editor_query', dict(context, domain='checkpoint'))
            money = next(row for row in listed['rows'] if row['id'] == 'checkpoint.money')
            edits = {
                money['id']: 4321,
                'progression.rune.LadderKey': True,
                'progression.blueprint.0.investedCells': 17,
                'progression.forge.1': 333,
            }
            for field, value in edits.items():
                staged = editor.handle('save_editor_stage', dict(context, entryId=field, operation='set', value=value))
            self.assertEqual(staged['count'], len(edits))
            self.assertEqual(source.read_bytes(), original)
            self.assertEqual(editor.handle('save_editor_review', context)['count'], len(edits))
            receipt = editor.handle('save_editor_apply', context)
            self.assertTrue(receipt['applied'])
            reloaded = SlotCodec(source.name).load(source)
            for field, value in edits.items():
                self.assertEqual(reloaded.entries[field].value, value)
            previous = service.store.load_verified_snapshot(receipt['previousSnapshotId'])
            self.assertEqual((previous['root'] / 'files/fixture/user_0.dat').read_bytes(), original)


if __name__ == '__main__':
    unittest.main()
