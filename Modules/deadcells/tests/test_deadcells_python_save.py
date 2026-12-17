"""Portable Dead Cells fallback Save: codecs, editor Apply and backup membership."""

from __future__ import annotations

import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "Backend"))

from core.adapter import GameAdapterContext  # noqa: E402
from core.module_manifest import GameModuleManifest, SaveManagementSpec, SaveRootSpec  # noqa: E402
from core.protocol import JsonlRequestRouter  # noqa: E402
from core.save_service import CoreSaveService  # noqa: E402
from core.structured_save_edit import StructuredSaveEditSession  # noqa: E402
from deadcells_save_vectors import check_scalar_edit, scalar_slot, slot  # noqa: E402
from games.deadcells.adapter import DeadCellsAdapter  # noqa: E402
from games.deadcells.editor import SettingsCodec, SettingsFormatError, make_settings_editor, supports_settings  # noqa: E402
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


class SettingsCodecTests(unittest.TestCase):
    def test_saved_and_current_assist_edits_are_separate(self):
        raw = (
            b'{"savedAssistMode":{"revealMap":false,"enemyHealth":1},"assistMode":{"revealMap":true},"extra":["dc",2]}'
        )
        codec = SettingsCodec('steam/remote/dc_options.json')
        baseline = codec.decode(raw)
        self.assertEqual(codec.encode(baseline.stage({})), raw)
        draft = baseline.stage({'assist.revealMap': True, 'assist.enemyHealth': 0.25, 'assistCurrent.revealMap': False})
        self.assertFalse(baseline.entries['assist.revealMap'].value)
        self.assertEqual(draft.entries['assist.enemyHealth'].value, 0.25)
        self.assertEqual(
            json.loads(codec.encode(draft)),
            {
                'savedAssistMode': {'revealMap': True, 'enemyHealth': 0.25},
                'assistMode': {'revealMap': False},
                'extra': ['dc', 2],
            },
        )

    def test_custom_preset_preserves_unowned_options(self):
        codec = SettingsCodec('customGameData_1_customPreset_2.json')
        baseline = codec.decode(b'{"unlimitedAmmo":false,"startingMoney":5,"unknown":{"future":[1,true]}}')
        draft = baseline.stage({'custom.unlimitedAmmo': True, 'custom.startingMoney': 4321})
        self.assertEqual(
            json.loads(codec.encode(draft)),
            {
                'unlimitedAmmo': True,
                'startingMoney': 4321,
                'unknown': {'future': [1, True]},
            },
        )
        for edits in (
            {'custom.unlimitedAmmo': 1},
            {'custom.startingMoney': True},
            {'custom.startingMoney': -1},
            {'custom.unknown': 1},
        ):
            with self.assertRaises(SettingsFormatError):
                baseline.stage(edits)

    def test_candidate_applies_hot_through_core_with_a_verified_prewrite_copy(self):
        with tempfile.TemporaryDirectory(prefix='mgt-dc-settings-') as directory:
            base = Path(directory)
            source = base / 'dc_options.json'
            original = b'{"showModsUI":false,"opaque":"keep"}'
            source.write_bytes(original)
            spec = SaveManagementSpec(
                roots=(SaveRootSpec('fixture', str(base), ('dc_options.json',)),),
                provider=None,
                hot_backup=True,
                restore_policy='hotPreferred',
                staged_restore=True,
            )
            service = CoreSaveService('deadcells', spec, base / 'data', lambda: True)
            identity = {'rootId': 'fixture', 'relativePath': source.name}
            codec = SettingsCodec(source.name)
            session = StructuredSaveEditSession.open(service, identity, codec, target=identity)
            candidate = session.document.stage({'options.showModsUI': True})
            self.assertEqual(source.read_bytes(), original)
            receipt = session.apply(candidate)
            self.assertTrue(receipt['applied'])
            self.assertEqual(codec.load(source).entries['options.showModsUI'].value, True)
            previous = service.store.load_verified_snapshot(receipt['previousSnapshotId'])
            self.assertEqual((previous['root'] / 'files/fixture/dc_options.json').read_bytes(), original)
            self.assertEqual(json.loads(source.read_bytes())['opaque'], 'keep')

    def test_standard_editor_inventory_stage_and_apply(self):
        with tempfile.TemporaryDirectory(prefix='mgt-dc-editor-') as directory:
            base = Path(directory)
            options = base / 'dc_options.json'
            original = b'{"savedAssistMode":{"revealMap":false},"showModsUI":false,"opaque":[1]}'
            options.write_bytes(original)
            (base / 'customGameData_0.json').write_text('{"startingMoney":5}')
            (base / 'other_0.dat').write_bytes(b'untouched')
            spec = SaveManagementSpec(
                roots=(SaveRootSpec('fixture', str(base), ('*.json', '*.dat')),),
                provider=None,
                hot_backup=True,
                restore_policy='hotPreferred',
                staged_restore=True,
            )
            service = CoreSaveService('deadcells', spec, base / 'data', lambda: True)
            handle = make_settings_editor(lambda: service).handle
            inventory = handle('save_editor_inventory')
            option_identity = {'rootId': 'fixture', 'relativePath': options.name}
            self.assertEqual(inventory['defaultSource'], option_identity)
            self.assertCountEqual(
                [item['relativePath'] for item in inventory['sources']],
                ['dc_options.json', 'customGameData_0.json'],
            )
            opened = handle('save_editor_open', {'source': option_identity})
            context = {key: opened[key] for key in ('workspaceId', 'baselineGeneration')}
            self.assertEqual(opened['target'], option_identity)
            listing = handle('save_editor_query', dict(context, domain='assist', language='zh-CN'))
            row = listing['rows'][0]
            self.assertEqual((row['id'], row['name'], row['value']), ('assist.revealMap', '显示全地图', False))
            staged = handle('save_editor_stage', dict(context, entryId=row['id'], operation='set', value=True))
            self.assertEqual(staged['count'], 1)
            self.assertEqual(options.read_bytes(), original)
            reviewed = handle('save_editor_review', context)
            self.assertEqual(reviewed['count'], 1)
            receipt = handle('save_editor_apply', context)
            self.assertTrue(receipt['applied'])
            self.assertTrue(json.loads(options.read_bytes())['savedAssistMode']['revealMap'])
            previous = service.store.load_verified_snapshot(receipt['previousSnapshotId'])
            self.assertEqual((previous['root'] / 'files/fixture/dc_options.json').read_bytes(), original)

            custom_identity = {'rootId': 'fixture', 'relativePath': 'customGameData_0.json'}
            switched = handle('save_editor_open', {'source': custom_identity, 'target': option_identity})
            self.assertEqual(switched['target'], custom_identity)
            baseline = {key: switched[key] for key in ('workspaceId', 'baselineGeneration')}
            with self.assertRaisesRegex(ValueError, 'target is missing or unsupported'):
                handle('save_editor_target', dict(baseline, target=option_identity))
            self.assertEqual((base / 'other_0.dat').read_bytes(), b'untouched')

    def test_malformed_settings_do_not_produce_editable_candidates(self):
        self.assertFalse(supports_settings('user_0.dat'))
        self.assertFalse(supports_settings('other.json'))
        codec = SettingsCodec('dc_options.json')
        for raw in (
            b'[]',
            b'{',
            b'{"showModsUI":false,"showModsUI":true}',
            b'{"showModsUI":true,"extra":NaN}',
            b'{"showModsUI":true,"extra":1e999}',
            b'{"savedAssistMode":{"revealMap":1}}',
        ):
            with self.assertRaises(SettingsFormatError):
                codec.decode(raw)


def write_files(steam_root, files):
    for relative, content in files.items():
        target = steam_root / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(content)



class BackupMembershipTests(unittest.TestCase):
    def test_backup_restore_and_checkpoint_steam_members(self):
        manifest = GameModuleManifest.load(ROOT / 'Modules/deadcells/module.json', layout='source')
        app = manifest.steam_app_id
        local = 'steamapps/common/Dead Cells/save'
        cloud = f'userdata/1234/{app}/remote'
        cloud_peer = f'userdata/5678/{app}/remote'
        before = {
            f'{local}/user_0.dat': b'local slot before',
            f'{local}/customGameData_0_customPreset_1.json': b'{"preset":1}',
            f'{cloud}/user_0.dat': b'cloud slot before',
            f'{cloud_peer}/dc_options.json': b'{"options":1}',
        }
        outside = {
            f'{local}/user_backup.dat': b'not a live slot',
            f'{local}/user_0.dat.bak': b'older backup',
            f'{cloud}/customGameData_0_extra.json': b'not a game settings name',
            f'userdata/shared/{app}/remote/user_0.dat': b'not a Steam account ID',
            'userdata/1234/123/remote/user_0.dat': b'another Steam app',
        }
        after = {path: b'changed-' + content for path, content in before.items()}

        with tempfile.TemporaryDirectory(prefix='mgt-deadcells-save-') as directory:
            home = Path(directory)
            steam_root = home / 'Library/Application Support/Steam'
            write_files(steam_root, {**before, **outside})
            with patch.dict(os.environ, {'HOME': directory}):
                context = GameAdapterContext.from_manifest(manifest, home=home)
                router = JsonlRequestRouter(
                    DeadCellsAdapter(context), save_data_root=home / 'trainer', target_running_probe=lambda: True
                )

                def command(action, **params):
                    reply = router.handle({'id': action, 'command': f'core.save.{action}', 'params': params})
                    assert reply['ok'], reply
                    return reply['result']

                backup = command('backup', name='Dead Cells fixture')['operation']
                assert backup['hot'] is True and backup['fileCount'] == len(before), backup
                snapshot = Path(command('open_folder', snapshotId=backup['id'])['folder'])
                expected_contents = {
                    'local/user_0.dat': before[f'{local}/user_0.dat'],
                    'local/customGameData_0_customPreset_1.json': before[f'{local}/customGameData_0_customPreset_1.json'],
                    f'steam/1234/{app}/remote/user_0.dat': before[f'{cloud}/user_0.dat'],
                    f'steam/5678/{app}/remote/dc_options.json': before[f'{cloud_peer}/dc_options.json'],
                }
                files = snapshot / 'files'
                assert {
                    path.relative_to(files).as_posix(): path.read_bytes() for path in files.rglob('*') if path.is_file()
                } == expected_contents

                write_files(steam_root, after)
                result = command('restore', snapshotId=backup['id'])
                restored = result['operation']
                assert restored['restored'] and restored['hot'], restored
                assert restored['fileCount'] == len(before), restored
                assert result['pendingRestore'] is None, result
                assert {path: (steam_root / path).read_bytes() for path in before} == before
                assert {path: (steam_root / path).read_bytes() for path in outside} == outside

                # Before overwriting the fixture, Core retained every modified original.
                trainer = router.save_service
                for relative, contents in expected_contents.items():
                    root_id, source = relative.split('/', 1)
                    _, recovered = trainer.read_source_file(root_id, source, restored['previousSnapshotId'])
                    assert recovered == b'changed-' + contents


if __name__ == '__main__':
    unittest.main(verbosity=2)
