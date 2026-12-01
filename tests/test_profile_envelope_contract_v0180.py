import json
import logging
import sys
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root/'Backend'))

from games.hades2.persistence import UnsupportedSchemaVersionError
from games.hades2.preferences import DESIRED_STATE_SCHEMA_VERSION, Hades2PreferenceStore
from games.hades2.profile_service import PROFILE_SCHEMA_VERSION, Hades2ProfileService

base = Path(tempfile.mkdtemp(prefix='mgt-profile-envelope-v0180-'))
service = Hades2ProfileService(base/'profiles')
desired = {'invincibility': False}
normalized_desired = Hades2PreferenceStore.normalize(desired)

# Current-version writes have the complete envelope and remain loadable.
service.save('stable', desired, {'invincibility': {'keyCode':18,'modifiers':6144,'keyLabel':'1'}})
stable_path = service.path('stable')
stable_doc = json.loads(stable_path.read_text(encoding='utf-8'))
assert set(stable_doc) == {'schemaVersion','desiredSchemaVersion','name','updatedAt','desired','shortcuts'}
assert stable_doc['schemaVersion'] == PROFILE_SCHEMA_VERSION
assert stable_doc['desiredSchemaVersion'] == DESIRED_STATE_SCHEMA_VERSION
assert service.load('stable')['desired'] == normalized_desired

# Profiles are current-schema-only; an old envelope is preserved but not read.
legacy_path = service.path('legacy')
legacy_bytes = json.dumps({
    'name':'legacy','updatedAt':'','desired':desired,'legacyMetadata':{'source':'old'},
}).encode('utf-8')
legacy_path.write_bytes(legacy_bytes)
assert all(row['name'] != 'legacy' for row in service.list())
try:
    service.load('legacy')
except UnsupportedSchemaVersionError:
    pass
else:
    raise AssertionError('legacy Profile was accepted')
assert legacy_path.read_bytes() == legacy_bytes

# An explicit save is a replacement operation and writes the current schema.
service.save('legacy', desired, {'invincibility': {'keyCode':18,'modifiers':6144,'keyLabel':'1'}})
assert service.load('legacy')['desired'] == normalized_desired
assert json.loads(legacy_path.read_text())['schemaVersion'] == PROFILE_SCHEMA_VERSION

logging.disable(logging.CRITICAL)
try:
    # Current schemas have an explicit envelope. Unknown top-level fields indicate that the
    # document does not match the schema it claims and are quarantined.
    unknown_path = service.path('unknown-field')
    unknown_path.write_text(json.dumps({
        'schemaVersion':PROFILE_SCHEMA_VERSION,
        'desiredSchemaVersion':DESIRED_STATE_SCHEMA_VERSION,
        'name':'unknown-field','updatedAt':'2026-09-18T00:00:00+0000',
        'desired':desired,'surprise':True,
    }), encoding='utf-8')
    assert all(row['name'] != 'unknown-field' for row in service.list())
    assert not unknown_path.exists()
    assert len(list((base/'profiles').glob(unknown_path.name + '.corrupt-*'))) == 1

    # Wrong container types are corrupt envelope data rather than a silent
    # request to reset shortcuts.
    bad_shortcuts_path = service.path('bad-shortcuts')
    bad_shortcuts_path.write_text(json.dumps({
        'schemaVersion':PROFILE_SCHEMA_VERSION,
        'desiredSchemaVersion':DESIRED_STATE_SCHEMA_VERSION,
        'name':'bad-shortcuts','updatedAt':'2026-09-18T00:00:00+0000',
        'desired':desired,'shortcuts':['invincibility'],
    }), encoding='utf-8')
    try:
        service.load('bad-shortcuts')
    except ValueError:
        pass
    else:
        raise AssertionError('invalid shortcut container was accepted')
    assert not bad_shortcuts_path.exists()

    # A profile whose embedded name does not hash back to its actual file would
    # appear in the list but could never be loaded by that displayed name.
    ghost_path = service.path('actual-name')
    ghost_path.write_text(json.dumps({
        'schemaVersion':PROFILE_SCHEMA_VERSION,
        'desiredSchemaVersion':DESIRED_STATE_SCHEMA_VERSION,
        'name':'displayed-other-name','updatedAt':'2026-09-18T00:00:00+0000',
        'desired':desired,
    }), encoding='utf-8')
    assert all(row['name'] != 'displayed-other-name' for row in service.list())
    assert not ghost_path.exists()

    # Versioned writes always carry a usable timestamp; a malformed current
    # envelope cannot masquerade as a valid row.
    missing_time_path = service.path('missing-time')
    missing_time_path.write_text(json.dumps({
        'schemaVersion':PROFILE_SCHEMA_VERSION,
        'desiredSchemaVersion':DESIRED_STATE_SCHEMA_VERSION,
        'name':'missing-time','desired':desired,
    }), encoding='utf-8')
    assert all(row['name'] != 'missing-time' for row in service.list())
    assert not missing_time_path.exists()
finally:
    logging.disable(logging.NOTSET)

# Service callers cannot silently omit malformed desired/shortcut inputs.
try:
    service.save('invalid-desired', [], {})
except ValueError:
    pass
else:
    raise AssertionError('non-object desired state was saved')
assert not service.path('invalid-desired').exists()

try:
    service.save('invalid-shortcuts', desired, 'bad')
except ValueError:
    pass
else:
    raise AssertionError('non-object shortcuts were silently discarded')
assert not service.path('invalid-shortcuts').exists()

# The ordinary name-based action must protect a future document. Explicit
# delete of a row identified as newer can remove it without interpreting it.
future_path = service.path('future')
future_doc = {
    'schemaVersion':PROFILE_SCHEMA_VERSION + 1,
    'name':'future','updatedAt':'2026-09-18T00:00:00+0000','desired':desired,
}
future_path.write_text(json.dumps(future_doc, sort_keys=True), encoding='utf-8')
try:
    service.delete('future')
except UnsupportedSchemaVersionError:
    assert future_path.exists()
else:
    raise AssertionError('name-based delete removed a newer profile')
row = next(row for row in service.list() if row['name'] == 'future')
assert row['newerSchemaVersion'] == str(PROFILE_SCHEMA_VERSION + 1)
assert all(row['name'] != 'future' for row in service.manage_newer('delete', row['id'])['profiles'])
assert not future_path.exists()

print('profile_envelope_contract_v0180_ok')
