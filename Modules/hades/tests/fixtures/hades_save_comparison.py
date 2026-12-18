"""Synthetic fixtures and the Python Save service for the remaining legacy Hades workspace case."""

from pathlib import Path

from core.module_manifest import SaveManagementSpec, SaveRootSpec
from core.save_service import CoreSaveService
from hades_save import build_save, sized


def environment(base, *, running=False, game_id='hades'):
    base = Path(base)
    saves = base / 'saves'
    saves.mkdir(parents=True)
    (saves / 'Profile1.sav').write_bytes(build_save())
    (saves / 'Profile2.sav').write_bytes(build_save(900, 'target-original'))
    (saves / 'Profile1_Temp.sav').write_bytes(build_save(99, 'independent-temp'))
    (saves / 'Profile1.v.sav').write_bytes(b'native-validation-marker')
    (saves / 'Profile1.sjson').write_bytes(b'fixture settings')
    (saves / 'activeProfile').write_bytes(b'SGB1' + sized('Profile1'))
    spec = SaveManagementSpec(roots=(SaveRootSpec('main', str(saves), ('Profile*.sav', 'Profile*.sjson', 'activeProfile')),),
                             provider=None, hot_backup=True, restore_policy='stoppedOnly', staged_restore=True)
    service = CoreSaveService(game_id, spec, base / 'data', target_running_probe=lambda: running)
    return saves, service
