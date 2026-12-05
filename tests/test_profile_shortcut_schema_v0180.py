import json
import sys
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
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

# Empty/invalid shortcut patches remain empty and current schema accepts chord
# objects only. Legacy integer digit layouts are deliberately not Profile-compatible.
assert _normalize_shortcuts(None) == {}
assert _normalize_shortcuts({}) == {}
assert _normalize_shortcuts({'invincibility': 1, 'disableAll': 0}) == {}
future = {'futureFeature': chord(18,6144,'1')}
assert _normalize_shortcuts(future) == future
future_collision = {
    'aaaFutureFeature': chord(18,6144,'1'),
    'invincibility': chord(18,6144,'1'),
}
assert _normalize_shortcuts(future_collision) == future_collision, (
    'backend preserves forward-compatible IDs and leaves shortcut ordering to the Swift action registry'
)
many_future = {
    f'futureFeature{i}': chord(100 + i, 6144, f'K{i}')
    for i in range(70)
}
assert _normalize_shortcuts(many_future) == many_future, (
    'normalization must not silently truncate forward-compatible action IDs'
)
assert _normalize_shortcuts({'bad action': chord(18,6144,'1')}) == {}
assert _normalize_shortcuts({'../escape': chord(18,6144,'1')}) == {}

valid = {
    'invincibility': chord(18,6144,'1'),
    'infiniteHealth': chord(19,6144,'2'),
    'infiniteMoney': chord(5,6144,'G'),
}
assert _normalize_shortcuts(valid) == valid
assert _normalize_shortcuts({'gardenQoL': chord(5,6144,'G'), 'damageEnabled': chord(26,6144,'7'), **valid}) == valid
versioned = {"_layoutVersion": 1, **valid}
assert _normalize_shortcuts(versioned) == versioned
future_layout_version = {"_layoutVersion": 2, **valid}
assert _normalize_shortcuts(future_layout_version) == future_layout_version, (
    "preserve a future shortcut-layout marker so the frontend can report that it left shortcuts unchanged"
)
assert _normalize_shortcuts({"_layoutVersion": True, **valid}) == valid


# Backend preserves duplicate assignments instead of making UI-order decisions.
# The current Swift shortcut store owns conflict resolution for action IDs it knows;
# this also prevents an unknown future action from deleting a current assignment.
duplicated = {
    'invincibility': chord(18, 6144, '1'),
    'infiniteHealth': chord(18, 6144, '1'),
    'disableAll': chord(29, 6144, '0'),
}
assert _normalize_shortcuts(duplicated) == duplicated

# Chord envelope is deliberately strict. Legacy integers, unknown modifier
# bits, booleans masquerading as ints, control characters and out-of-range
# values are not persisted.
invalid = {
    'invincibility': {'keyCode': True, 'modifiers': 6144, 'keyLabel': '1'},
    'infiniteHealth': {'keyCode': 19, 'modifiers': -1, 'keyLabel': '2'},
    'forceDuo': {'keyCode': 8, 'modifiers': 1, 'keyLabel': 'C'},
    'infiniteMana': {'keyCode': 20, 'modifiers': 6144, 'keyLabel': '\n'},
    'instantCastCooldown': {'keyCode': 70000, 'modifiers': 6144, 'keyLabel': '4'},
    'hexAlwaysReady': {'keyCode': 23, 'modifiers': 6144, 'keyLabel': '5', 'extra': 1},
}
assert _normalize_shortcuts(invalid) == {}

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
