"""Generated format-1 slots exercise the binary codec and Core Editor dispatch."""

from __future__ import annotations

from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / 'Backend'))
from deadcells_save_vectors import check_scalar_edit, scalar_slot, slot  # noqa: E402
from core.module_manifest import SaveManagementSpec, SaveRootSpec  # noqa: E402
from core.save_service import CoreSaveService  # noqa: E402
from games.deadcells.editor import make_settings_editor  # noqa: E402
from games.deadcells.editor.binary import SlotCodec  # noqa: E402
from games.deadcells.editor.binary.save_container import SaveContainer, SaveFormatError  # noqa: E402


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
