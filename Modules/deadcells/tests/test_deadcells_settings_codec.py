"""Typed, byte-first tests for native settings editing; no installed game needed."""

from __future__ import annotations

import json
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / 'Backend'))
from core.module_manifest import SaveManagementSpec, SaveRootSpec  # noqa: E402
from core.save_service import CoreSaveService  # noqa: E402
from core.structured_save_edit import StructuredSaveEditSession  # noqa: E402
from games.deadcells.editor import SettingsCodec, SettingsFormatError, make_settings_editor, supports_settings  # noqa: E402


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


if __name__ == '__main__':
    unittest.main()
