"""Hades module identity, request ownership and safe feature scope."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from types import SimpleNamespace
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'Backend'))
sys.path.insert(0, str(ROOT / "tests"))

from core.adapter import AdapterError, GameAdapterContext
from core.module_manifest import GameModuleManifest
from core.target_probe import AmbiguousTargetError, locate_target
from games.hades.adapter import HadesAdapter
from games.hades.preferences import HadesPreferenceStore
from games.hades.recovery import HadesRecoveryJournal


class Runtime:
    def __init__(self):
        self.calls = []
        self.connected = False
        self.invincible = False
        self.speed = 1.0

    def connect(self, pid, executable, features=None):
        self.calls.append(('connect', pid, executable))
        self.connected = True
        return self.status()

    def status(self):
        return {'connected': self.connected, 'heroReady': self.connected,
                'invincible': self.invincible, 'health': 50, 'maxHealth': 100,
                'money': 25, 'pid': 42 if self.connected else None}

    def current_game_speed(self):
        return self.speed

    def set_game_speed(self, value):
        self.speed = value
        return value

    def command(self, method, params):
        self.calls.append((method, params))
        if method == 'set_feature':
            assert params['feature'] == 'invincibility'
            self.invincible = params['value']
        else:
            assert method == 'disable_all'
            self.invincible = False
        return self.status()

    def disconnect(self):
        self.calls.append(('disconnect',))
        self.speed = 1.0
        self.connected = False
        return self.status()

    def close(self):
        self.calls.append(('close',))
        self.connected = False


test_data = tempfile.TemporaryDirectory(prefix='hades-module-')
manifest = GameModuleManifest.load(ROOT / 'Modules/hades/module.json')
context = GameAdapterContext.from_manifest(manifest, home=Path(test_data.name))
preferences = HadesPreferenceStore(Path(test_data.name) / 'preferences.json')
runtime = Runtime()
adapter = HadesAdapter(context, runtime=runtime, locate_process=lambda: (42, '/tmp/Hades/Game.macOS'), preferences=preferences)
assert adapter.dispatch('status', {}, 's0')['connected'] is False
assert runtime.calls == [], 'offline status must not launch a debugger'
assert adapter.dispatch('connect', {}, 'c1')['connected'] is True
assert runtime.calls[0] == ('connect', 42, '/tmp/Hades/Game.macOS')
with patch('games.hades.adapter.bounded_run') as mock_launch:
    assert adapter.dispatch('launch', {}, 'launch')['connected'] is True
    assert mock_launch.call_args.args[:2] == (['/usr/bin/open', context.steam_launch_url], 10.0)
invincible = {'feature': 'invincibility', 'value': True}
assert adapter.dispatch('set_feature', invincible, 'm1')['invincible'] is True
assert runtime.calls[-1] == ('set_feature', invincible)
assert adapter.dispatch('disconnect', {}, 'd1')['connected'] is False
assert runtime.invincible, 'manual disconnect preserves the current game effect'
assert adapter.dispatch('connect', {}, 'c2')['invincible'] is True
assert adapter.dispatch('disable_all', {}, 'x1')['invincible'] is False
try:
    adapter.dispatch('set_feature', {'feature': 'invincibility', 'value': 'false'}, 'invalid')
except AdapterError as error:
    assert error.code == 'invalid_value', error.code
else:
    raise AssertionError('non-boolean intent must be rejected before runtime mutation')
try:
    adapter.dispatch('set_invincibility', {'value': True}, 'retired')
except AdapterError as error:
    assert error.code == 'unknown_command', error.code
else:
    raise AssertionError('the retired set_invincibility alias still mutates the runtime')
assert runtime.calls[-1] == ('disable_all', {}), 'a rejected request reached runtime mutation'
adapter.close()
assert runtime.calls[-1] == ('close',)

from core.sidecar import SidecarTerminalError
from games.hades.client import HadesRuntimeClient


class Sidecar:
    started = True
    terminal = False

    def __init__(self):
        self.calls = []

    def request(self, method, params, **options):
        self.calls.append((method, params, options))
        if method == 'set_feature':
            self.terminal = True
            self.started = False
            raise SidecarTerminalError('acknowledgement lost', outcome_unknown=True)
        return {'result': {'connected': method != 'disconnect', 'heroReady': True, 'pid': 42}}

    def close(self):
        self.started = False


sidecar = Sidecar()
client = HadesRuntimeClient(sidecar, recovery=HadesRecoveryJournal(Path(test_data.name) / 'runtime.json'), identity=lambda pid: str(pid))
client.connect(42, '/tmp/Hades/Game.macOS')
try:
    client.command('set_feature', {'feature': 'invincibility', 'value': True})
except AdapterError as error:
    assert error.code == 'outcome_unknown'
else:
    raise AssertionError('a lost mutation acknowledgement must remain unknown')
sent = len(sidecar.calls)
try:
    client.connect(42, '/tmp/Hades/Game.macOS')
except AdapterError as error:
    assert error.code == 'restart_required'
else:
    raise AssertionError('unknown native call must block reconnect to the same process')
assert len(sidecar.calls) == sent, 'unknown mutation must not be replayed'
replacement = Sidecar()
client._new_sidecar = lambda: replacement
assert client.connect(43, '/tmp/Hades/Game.macOS')['connected']
assert replacement.calls[0][0] == 'connect', 'a new process gets a new connection, never a replay'


no_game = HadesAdapter(context, runtime=Runtime(), locate_process=lambda: None, preferences=preferences)
try:
    no_game.dispatch('connect', {}, 'missing')
except AdapterError as error:
    assert error.code == 'game_not_running'
    assert error.presentation.startswith('hades.')
else:
    raise AssertionError('missing game must have a typed failure')

# A declared target change reaches process discovery and launch through the
# same parsed context used by the Host; no supported game image is changed.
with tempfile.TemporaryDirectory(prefix="mgt-hades-target-metadata-") as temporary:
    module_dir = Path(temporary)
    declared = json.loads((ROOT / "Modules/hades/module.json").read_text())
    declared["targetApplication"]["processName"] = "ChangedTarget"
    declared["targetApplication"]["executablePathSuffix"] = "Fixture/ChangedTarget"
    declared["steamAppId"] = "2300"
    (module_dir / "module.json").write_text(json.dumps(declared))
    changed_context = GameAdapterContext.from_manifest(GameModuleManifest.load(module_dir / "module.json"), home=module_dir)
    changed_runtime = Runtime()
    changed = HadesAdapter(changed_context, runtime=changed_runtime,
        preferences=HadesPreferenceStore(module_dir / "preferences.json"))
    executable = str(Path("/tmp/Fixture/ChangedTarget").resolve())
    with patch(
        "core.target_probe.subprocess.run",
        return_value=SimpleNamespace(returncode=0, stdout="42 ChangedTarget\n", stderr=""),
    ) as ps_run, patch("core.target_probe.process_executable_path", return_value=executable):
        assert changed.dispatch("connect", {}, "changed-target")["connected"]
        assert ps_run.call_args.kwargs["timeout"] > 0
    assert changed_runtime.calls[0] == ("connect", 42, executable)
    with patch("core.target_probe.subprocess.run", return_value=SimpleNamespace(returncode=0, stdout="", stderr="")) as opened:
        changed.dispatch("launch", {}, "changed-launch")
        assert opened.call_args.args[0] == ["/usr/bin/open", "steam://run/2300"]
        assert opened.call_args.kwargs["timeout"] > 0
    changed.close()

# Process-list command names are candidate hints only; the kernel path owns identity.
hades_manifest = GameModuleManifest.load(ROOT / 'Modules/hades/module.json')
expected_executable = str(Path(
    '/Users/test/Library/Application Support/Steam/steamapps/common/Hades/'
    'Game.macOS.app/Contents/MacOS/Game.macOS'
).resolve())
unrelated_executable = str(Path('/tmp/Other/Game.macOS').resolve())
with patch(
    'core.target_probe.subprocess.run',
    return_value=SimpleNamespace(returncode=0, stdout='42 Game.macOS\n43 Game.macOS\n', stderr=''),
):
    with patch('core.target_probe.process_executable_path',
               side_effect=lambda pid: expected_executable if pid == 42 else unrelated_executable):
        located = locate_target(hades_manifest)
        assert located is not None and (located.pid, str(located.executable_path)) == (42, expected_executable), (
            'basename-only comm must resolve through the actual executable path'
        )

with patch(
    'core.target_probe.subprocess.run',
    return_value=SimpleNamespace(returncode=0, stdout=f'42 {expected_executable}\n', stderr=''),
):
    with patch('core.target_probe.process_executable_path', return_value=None):
        located = locate_target(hades_manifest)
        assert located is not None and (located.pid, str(located.executable_path)) == (42, expected_executable), (
            'a full matching ps path remains a valid fallback if proc_pidpath is unavailable'
        )

with patch(
    'core.target_probe.subprocess.run',
    return_value=SimpleNamespace(returncode=0, stdout='42 Game.macOS\n43 Game.macOS\n', stderr=''),
):
    with patch('core.target_probe.process_executable_path', return_value=expected_executable):
        try:
            locate_target(hades_manifest)
        except AmbiguousTargetError:
            pass
        else:
            raise AssertionError('multiple matching Hades processes must fail closed')
        default_context = GameAdapterContext.from_manifest(hades_manifest, home=Path(test_data.name))
        default_adapter = HadesAdapter(default_context, preferences=preferences)
        try:
            default_adapter.locate_process()
        except AdapterError as error:
            assert error.code == 'ambiguous_target' and error.presentation == 'hades.error.ambiguousTarget', error
        else:
            raise AssertionError('HadesAdapter.locate_process must map AmbiguousTargetError to AdapterError')
        finally:
            default_adapter.close()


source = (ROOT / 'Modules/hades/backend/runtime.lua').read_text()
from lua_runtime_support import require_lua52
lua = require_lua52('Hades module feature ownership')
harness = r'''
local calls = {}
CurrentRun = {Money=25,InvulnerableFlags={NativeMenu=true},Hero={ObjectId=10,Health=50,MaxHealth=100,InvulnerableFlags={NativeMenu=true}}}
local thingProperties = {}
function GetThingDataValue(args) return thingProperties[args.Property] or false end
function SetThingProperty(args) thingProperties[args.Property] = args.Value end
SetPlayerInvulnerable = function(flag)
  calls[#calls+1] = {'enable',flag}
  CurrentRun.Hero.InvulnerableFlags[flag]=true
  CurrentRun.InvulnerableFlags[flag]=true
end
SetPlayerVulnerable = function(flag)
  calls[#calls+1] = {'disable',flag}
  CurrentRun.Hero.InvulnerableFlags[flag]=nil
  CurrentRun.InvulnerableFlags[flag]=nil
end
local runtime = assert(load(SOURCE))()
local before = runtime.status()
assert(before.heroReady and not before.invincible)
local enabled = runtime.set_feature("invincibility", true)
assert(enabled.invincible and CurrentRun.InvulnerableFlags.NativeMenu)
assert(CurrentRun.Hero.InvulnerableFlags.NativeMenu)
local disabled = runtime.set_feature("invincibility", false)
assert(not disabled.invincible and CurrentRun.InvulnerableFlags.NativeMenu)
assert(CurrentRun.Hero.InvulnerableFlags.NativeMenu)
assert(calls[1][2] == calls[2][2] and calls[1][2] ~= 'Generic')
assert(not pcall(runtime.set_feature, "invincibility", "true") and #calls == 2)
CurrentRun = nil
assert(not runtime.status().heroReady)
-- Without a hero the durable intent is kept and native work waits for a mount.
local detached = runtime.set_feature("invincibility", true)
assert(not detached.heroReady and not detached.invincible and runtime.features.invincibility == true)
assert(#calls == 2)
print('hades_runtime_ownership_ok')
'''
proc = subprocess.run(
    [lua, '-'], input='local SOURCE=' + json.dumps(source) + '\n' + harness,
    capture_output=True, text=True,
)
assert proc.returncode == 0, proc.stderr
print(proc.stdout.strip())
print('hades_module_ok')
test_data.cleanup()
