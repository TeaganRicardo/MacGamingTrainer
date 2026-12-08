import ast
import io
import json
import logging
import plistlib
import sys
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root/'Backend'))

from core.adapter import GameAdapter, GameAdapterContext
from core.module_manifest import GameModuleManifest, ManifestError
import core.protocol as core_protocol
from core.protocol import (
    APP_BACKEND_VERSION,
    HOST_PROTOCOL_VERSION,
    JsonlRequestRouter,
)
from core.registry import available_games, create_adapter
from core.server import encode_reply


class FakeAdapter(GameAdapter):
    def __init__(self, context):
        super().__init__(context)
        self.state = {'connected': False}
        self.calls = []
        self.closed = False

    def state_for_error(self):
        return self.state

    def dispatch(self, command, params, request_id):
        self.calls.append((command, dict(params), request_id))
        if command == 'fail':
            raise ValueError('bad fake request')
        if command == 'scalar':
            return 1
        if command == 'nan':
            return {'value': float('nan')}
        if command == 'bytes':
            return {'value': b'not-json'}
        if command == 'bad-state':
            self.state = {'unsafe': {1, 2}}
            raise RuntimeError('bad state')
        return {'command': command, 'params': params, 'requestId': request_id}

    def close(self):
        self.closed = True


product_version = plistlib.loads((root/'Info.plist').read_bytes())['CFBundleShortVersionString']
assert HOST_PROTOCOL_VERSION == 6
assert not hasattr(core_protocol, 'PROTOCOL_VERSION'), 'obsolete protocol alias was restored'
assert APP_BACKEND_VERSION == product_version
games = available_games()
assert games and all("id" in row and "protocolVersion" in row for row in games), games

context = GameAdapterContext(
    game_id='fake', display_name='Fake Game', module_protocol_version=7,
    module_dir=root, public_metadata={'id':'fake','displayName':'Fake Game','protocolVersion':7},
)
adapter = FakeAdapter(context)
router = JsonlRequestRouter(adapter)
hello = router.handle({'id':'hello','command':'hello','params':{}})
assert hello['ok'] and hello['protocolVersion'] == 6
assert hello['gameID'] == 'fake' and hello['moduleProtocolVersion'] == 7
assert hello['result']['backendVersion'] == product_version
reply = router.handle({'id':'a','command':'poke','params':{'x':1}})
assert reply['ok'] and reply['result']['command'] == 'poke'
assert router.handle({'id':'a','command':'poke','params':{'x':1}}) == reply
assert len(adapter.calls) == 1
assert router.handle({'id':'a','command':'poke','params':{'x':2}})['error']['code'] == 'duplicate_conflict'
logging.disable(logging.CRITICAL)
try:
    failed = router.handle({'id':'b','command':'fail','params':{}})
    assert failed['error']['code'] == 'invalid_request'
    assert failed['error']['presentation'] == 'host.backend.error.invalidRequest'
    assert failed['error']['diagnostic'] == 'bad fake request'
    assert failed['state'] == {'connected': False}
    scalar = router.handle({'id':'c','command':'scalar','params':{}})
    assert scalar['error']['code'] == 'outcome_unknown'
    assert scalar['error']['outcomeUnknown'] and scalar['error']['terminal']
    assert scalar['error']['presentation'] == 'host.backend.error.outcomeUnknown'
    assert 'JSON object' in scalar['error']['diagnostic']
    for request_id, command in (('d','nan'),('e','bytes')):
        unsafe = router.handle({'id':request_id,'command':command,'params':{}})
        assert unsafe['ok'] is False and unsafe['error']['code'] == 'outcome_unknown'
        assert unsafe['error']['presentation'] == 'host.backend.error.outcomeUnknown'
        before_replay = len(adapter.calls)
        assert router.handle({'id':request_id,'command':command,'params':{}}) == unsafe
        assert len(adapter.calls) == before_replay, 'unknown result was executed twice'
        assert 'non-JSON-safe' in unsafe['error']['diagnostic']
        json.dumps(unsafe, ensure_ascii=False, allow_nan=False)
    bad_state = router.handle({'id':'f','command':'bad-state','params':{}})
    assert bad_state['ok'] is False and 'state' not in bad_state
    assert bad_state['error']['presentation'] == 'host.backend.error.operationFailed'
    assert bad_state['error']['diagnostic'] == 'bad state'
    json.dumps(bad_state, ensure_ascii=False, allow_nan=False)
finally:
    logging.disable(logging.NOTSET)
assert router.handle({'id':'g','command':'poke','params':{'x':float('nan')}})['error']['code'] == 'invalid_request'
logging.disable(logging.CRITICAL)
try:
    fallback = json.loads(encode_reply(router, {'unsafe': {1, 2, 3}}))
finally:
    logging.disable(logging.NOTSET)
assert fallback['ok'] is False and fallback['error']['code'] == 'protocol_error'
assert fallback['error']['presentation'] == 'host.backend.error.protocolError'
assert fallback['error']['diagnostic'] == 'backend reply could not be serialized as strict JSON'
router.close(); assert adapter.closed

# Runtime consumes backend identity and declared app resources. Build and
# frontend configuration still belong to Tools/ validation.
project = Path(tempfile.mkdtemp(prefix='mgt-core-module-'))
modules = project/'Modules'; module_dir = modules/'other'
# The package directory shares the game's name so games.__path__ can expose it below.
package = module_dir/'other'
package.mkdir(parents=True)
(package/'__init__.py').write_text('')
(package / 'adapter.py').write_text('''
from core.adapter import GameAdapter
from core.save_resolution import DefaultSaveProvider

class OtherAdapter(GameAdapter):
    state = {"internal": True}
    def dispatch(self, command, params, request_id):
        return {"command": command}
    def close(self):
        pass

class NameFromModuleDirectory(DefaultSaveProvider):
    def describe_snapshot(self, files, created_at):
        return {"defaultName": (self.context.module_dir / "backup-name.txt").read_text()}
''')
resource_source = module_dir / 'Resources' / 'fixture-manual.txt'
resource_source.parent.mkdir()
resource_source.write_text('Fixture manual', encoding='utf-8')
(module_dir/'module.json').write_text(json.dumps({
    'id':'other','displayName':'Other Game','protocolVersion':11,
    'backend':{'adapter':'games.other.adapter:OtherAdapter','sourceDirectory':'other'},
    'targetApplication':{'processName':'Other Game','bundleIdentifier':'com.example.other.game'},
    'frontend':{'sourceDirectory':'Sources/Other','moduleType':'OtherModule'},
    'app':{'bundleIdentifier':'com.example.other'},
    'buildRequirements':{'lldbPython':False},
    'appResources':[{'source':'Resources/fixture-manual.txt','destination':'manual.txt'}],
}))
manifest = GameModuleManifest.load(module_dir/'module.json')
manifest.validate_adapter_package()
assert manifest.public_metadata() == {
    'id':'other','displayName':'Other Game','protocolVersion':11,
    'targetApplication':{'processName':'Other Game','bundleIdentifier':'com.example.other.game'},
}

# The explicit fixture module root is shared by discovery and imports.
try:
    rows = available_games(modules)
    assert rows == [{
        'id':'other','displayName':'Other Game','protocolVersion':11,
        'targetApplication':{'processName':'Other Game','bundleIdentifier':'com.example.other.game'},
    }]
    other = create_adapter('other', modules)
    assert other.dispatch('ping', {}, 'x') == {'command':'ping'}
    manual = other.context.module_resource_path('manual.txt')
    assert manual == resource_source.resolve()
    assert manual.read_text(encoding='utf-8') == 'Fixture manual'
    malformed = JsonlRequestRouter(other).handle({'id': 'bad-command', 'command': None})
    assert 'state' not in malformed
    other.close()

    # One unreadable sibling must not prevent the explicitly selected healthy
    # worker from starting. Inventory/build validation remains strict.
    broken = modules / "broken"
    broken.mkdir()
    (broken / "module.json").write_text("{broken JSON")
    diagnostic = io.StringIO()
    handler = logging.StreamHandler(diagnostic)
    logging.getLogger().addHandler(handler)
    try:
        healthy = create_adapter("other", modules)
        assert healthy.dispatch("ping", {}, "isolated") == {"command": "ping"}
        healthy.close()
    finally:
        logging.getLogger().removeHandler(handler)
    assert "broken/module.json" in diagnostic.getvalue(), diagnostic.getvalue()
    for operation in (lambda: available_games(modules), lambda: create_adapter("broken", modules)):
        try:
            operation()
        except ManifestError:
            pass
        else:
            raise AssertionError("selected or inventory-wide invalid metadata was ignored")
    try:
        create_adapter("missing", modules)
    except ValueError:
        pass
    else:
        raise AssertionError("unknown module was accepted")
    (broken / "module.json").unlink()
    broken.rmdir()
    duplicate = modules / "duplicate"
    duplicate.mkdir()
    (duplicate / "module.json").write_text((module_dir / "module.json").read_text())
    try:
        create_adapter("other", modules)
    except ManifestError:
        pass
    else:
        raise AssertionError("duplicate module identity was accepted")
    (duplicate / "module.json").unlink()
    duplicate.rmdir()

    original = json.loads((module_dir / "module.json").read_text())
    for invalid in (None, 0, True, "", "0", "１２", "1/2", "12\n"):
        (module_dir / "module.json").write_text(json.dumps({**original, "steamAppId": invalid}))
        try:
            create_adapter("other", modules)
        except ManifestError as error:
            assert "steamAppId" in str(error), error
        else:
            raise AssertionError(f"invalid Steam app ID was accepted: {invalid!r}")
    (module_dir / "module.json").write_text(json.dumps({**original, "steamAppId": "2300"}))
    launched = create_adapter("other", modules)
    assert launched.context.steam_launch_url == "steam://run/2300"
    assert "steamAppId" not in JsonlRequestRouter(launched).handle({
        "id": "other-hello", "command": "hello",
    })["result"]["game"]
    launched.close()

    saves = project / "other-saves"
    saves.mkdir()
    (saves / "slot.sav").write_bytes(b"synthetic save")
    (module_dir / "backup-name.txt").write_text("From the fixture module")
    original["saveManagement"] = {
        "roots": [{"id": "main", "path": str(saves), "include": ["*.sav"]}],
        "provider": "games.other.adapter:NameFromModuleDirectory",
    }
    (module_dir / "module.json").write_text(json.dumps(original))
    with_saves = JsonlRequestRouter(
        create_adapter("other", modules, home=project / "home"), target_running_probe=lambda: False
    )
    created = with_saves.handle({"id": "other-backup", "command": "core.save.backup"})
    assert created["ok"] is True, created
    snapshot = created["result"]["operation"]
    snapshot_dir = Path(snapshot["path"])
    assert snapshot["name"] == "From the fixture module"
    expected = project / "home/Library/Application Support/MacGamingTrainer/other/saves/snapshots"
    assert snapshot_dir.parent == expected.resolve()
    assert (snapshot_dir / "files/main/slot.sav").read_bytes() == b"synthetic save"
    with_saves.close()
finally:
    for key in list(sys.modules):
        if key == 'games.other' or key.startswith('games.other.'):
            sys.modules.pop(key, None)

foreign = modules/'foreign'; foreign.mkdir()
(foreign/'module.json').write_text(json.dumps({
    'id':'foreign','displayName':'Foreign','protocolVersion':1,
    'backend':{'adapter':'outside.adapter:Adapter'},
}))
try:
    GameModuleManifest.load(foreign/'module.json').validate_adapter_package()
except ManifestError: pass
else: raise AssertionError('runtime manifest accepted adapter outside its game package')

# Kept (structural): shared backend code names no game, game data or debugger.
# Comments and docstrings are prose, not dependencies, so only code is checked.
def core_code(path):
    tree = ast.parse(path.read_text(encoding='utf-8'))
    for node in ast.walk(tree):
        body = getattr(node, 'body', None)
        if (isinstance(node, (ast.Module, ast.ClassDef, ast.FunctionDef, ast.AsyncFunctionDef)) and body
                and isinstance(body[0], ast.Expr) and isinstance(body[0].value, ast.Constant)
                and isinstance(body[0].value.value, str)):
            body[0] = ast.Pass()
    return ast.unparse(tree)


core_text = '\n'.join(core_code(path) for path in (root/'Backend/core').glob('*.py'))
forbidden_tokens = {'import lldb', 'SteamSpec'}
for manifest_path in (root / 'Modules').glob('*/module.json'):
    manifest_data = json.loads(manifest_path.read_text(encoding='utf-8'))
    for key in ('id', 'displayName', 'steamAppId'):
        value = manifest_data.get(key)
        if isinstance(value, str) and value:
            forbidden_tokens.add(value)
for token in sorted(forbidden_tokens):
    assert token not in core_text, token

# The runtime manifest carries only fields consumed by the backend. Tools owns
# frontend compilation, build requirements, and app identity.
from dataclasses import fields
assert {field.name for field in fields(GameModuleManifest)} == {
    'id', 'display_name', 'module_protocol_version', 'adapter', 'process_name',
    'bundle_identifier', 'source_path', 'save_management', 'executable_path_suffix', 'steam_app_id', 'app_resources', 'layout',
}
print('backend_core_round12_ok')
