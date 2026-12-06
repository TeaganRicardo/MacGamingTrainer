import json
import sys
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(root/'Backend'))

from games.hades2.preferences import DESIRED_STATE_SCHEMA_VERSION
from games.hades2.profile_service import (
    PROFILE_SCHEMA_VERSION,
    Hades2ProfileService,
    _normalize_shortcuts,
)

assert PROFILE_SCHEMA_VERSION == 7

def chord(code, modifiers, label):
    return {'keyCode':code, 'modifiers':modifiers, 'keyLabel':label}

valid = {
    'invincibility': chord(18,6144,'1'),
    'infiniteHealth': chord(19,6144,'2'),
    'infiniteMoney': chord(5,6144,'G'),
}
assert _normalize_shortcuts({'gardenQoL': chord(5,6144,'G'), 'damageEnabled': chord(26,6144,'7'), **valid}) == valid

base = Path(tempfile.mkdtemp(prefix='mgt-profile-shortcuts-v4-'))
service = Hades2ProfileService(base/'profiles')
desired = {'invincibility': False}
service.save('chords', desired, valid)
on_disk = json.loads(service.path('chords').read_text(encoding='utf-8'))
assert on_disk['schemaVersion'] == PROFILE_SCHEMA_VERSION
assert on_disk['desiredSchemaVersion'] == DESIRED_STATE_SCHEMA_VERSION
assert on_disk['shortcuts'] == valid
assert service.load('chords')['shortcuts'] == valid
assert service.list() == [{'id':service.path('chords').stem,'name':'chords','updatedAt':on_disk['updatedAt'],'shortcuts':valid}]

# Current Profiles may omit shortcuts entirely; loading such a profile is an
# empty shortcut patch and must not reset the user's local layout.
path = service.path('no-shortcuts')
path.write_text(json.dumps({
    'schemaVersion': PROFILE_SCHEMA_VERSION,
    'desiredSchemaVersion': DESIRED_STATE_SCHEMA_VERSION,
    'name': 'no-shortcuts',
    'updatedAt': '2026-09-18T00:00:00+0000',
    'desired': desired,
}), encoding='utf-8')
assert service.load('no-shortcuts')['shortcuts'] == {}

print('profile_shortcut_schema_v0180_ok')

# Backend persistence must not mirror Swift's action enum; future shortcut actions
# should not require a second manual allowlist update.
assert '_SHORTCUT_ACTIONS = (' not in (root/'Modules/hades2/backend/profile_service.py').read_text()
