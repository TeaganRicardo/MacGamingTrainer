"""Normal Hades II startup does not load Save Editor codecs before an editor request."""

import json
from pathlib import Path
import sys
import tempfile
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'Backend'))

from core.registry import create_adapter  # noqa: E402
from core.server import JsonlRequestRouter, process_line  # noqa: E402
from games.hades2 import adapter  # noqa: E402

EDITOR_MODULES = (
    'games.hades2.save_workspace',
    'games.hades2.save_advanced',
    'games.hades2.save_container',
)


def initial_preferences(game):
    game.preferences = game._default_preferences()
    game.preference_initialized = False
    game.preference_write_blocked = False
    game._preference_runtime_dirty = False
    game._preference_persistence_dirty = False


with (
    tempfile.TemporaryDirectory() as home,
    patch.object(adapter.Hades2Adapter, '_load_preferences', initial_preferences),
    patch.object(adapter.Hades2Adapter, '_locate_target', return_value=None),
    patch.object(adapter.Hades2Adapter, '_recovery_observation', return_value=None),
    patch.object(adapter, 'migrate_legacy_root_data_dir', return_value=()),
    patch.object(adapter.preparation, 'resolve_paths', return_value=(Path(home) / 'Absent.app', None, None)),
):
    game = create_adapter('hades2', home=Path(home))
    router = JsonlRequestRouter(game)
    try:
        def request(identity, command, params=None):
            raw = process_line(router, json.dumps({'id': identity, 'command': command, 'params': params or {}}))
            reply = json.loads(raw)
            assert reply['id'] == identity and reply['gameID'] == 'hades2', reply
            return reply

        assert request('hello', 'hello')['ok']
        assert request('scan', 'scan')['error']['presentation'] == 'hades2.error.gameNotInstalled'
        invalid = request('invalid-inventory', 'save_editor_inventory', {'snapshotId': 1})
        assert invalid['error']['presentation'] == 'hades2.saveEditor.error.invalidQuery', invalid
        assert not any(name in sys.modules for name in EDITOR_MODULES), tuple(
            name for name in EDITOR_MODULES if name in sys.modules
        )

        # Retain the actual inventory logic and protocol; the data service
        # sees an empty in-memory fixture and never opens a save.
        with patch.object(router.save_service, 'source_files_with_bytes', return_value=([], {})) as sources:
            for identity in ('first-inventory', 'next-inventory'):
                reply = request(identity, 'save_editor_inventory')
                assert reply['ok'], reply
                assert reply['result'] == {'sources': [], 'targets': [], 'defaultSource': None}, reply
            assert sources.call_count == 2
        assert 'games.hades2.save_workspace' in sys.modules
    finally:
        router.close()

print('hades2_cold_editor_loading_ok')
