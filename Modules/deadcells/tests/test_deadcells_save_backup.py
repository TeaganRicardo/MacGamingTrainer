"""The module manifest feeds Dead Cells saves to Core's normal JSONL commands."""

# ruff: noqa: E402

import os
from pathlib import Path
import sys
import tempfile
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'Backend'))

from core.adapter import GameAdapterContext
from core.module_manifest import GameModuleManifest
from core.protocol import JsonlRequestRouter
from games.deadcells.adapter import DeadCellsAdapter


def write_files(steam_root, files):
    for relative, content in files.items():
        target = steam_root / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(content)


def run() -> None:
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
    run()
    print('deadcells_save_backup_ok')
