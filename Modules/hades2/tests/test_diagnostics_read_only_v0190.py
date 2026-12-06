import json
import sys
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(root / "tests"))
sys.path.insert(0, str(root/'Backend'))

from games.hades2.adapter import Hades2Adapter
from games.hades2.diagnostics import build_diagnostics
from games.hades2.preferences import Hades2PreferenceStore
from hades2_lua_observation_fixture import LuaObservationTransport
from hades2_adapter_fixture import FakeTimeWarpController, hades2_adapter_context


# Exercise the real resident dispatch boundary: ordinary status reconciles
# existing intent, while terminal status observes without restoring hooks.
resident = LuaObservationTransport()
try:
    resident.evaluate('''
        local M = __MacGamingTrainerV1
        ManaDelta = function() end
        M.desiredFeatures.infiniteMana = true
        CurrentRun.Hero.Mana = 12
        local ready = M.dispatch('status', { includeCatalogs = false })
        assert(ready.activeFeatures.infiniteMana and CurrentRun.Hero.Mana == 50,
          'normal status skipped resident reconciliation')

        local replacement = function() end
        ManaDelta = replacement
        CurrentRun.Hero.Mana = 12
        M.terminalActionUnknown = true
        local observed = M.dispatch('status', { includeCatalogs = false })
        assert(observed.runtimeOutcomeUnknown, 'terminal status hid uncertainty')
        assert(ManaDelta == replacement and CurrentRun.Hero.Mana == 12,
          'terminal status restored desired hooks or changed game state')
    ''')
finally:
    resident.close()


class FakeTransport:
    def __init__(self):
        self.pid = 7331
        self.last_duration = 0.02
        self.calls = 0
    def alive(self): return True
    def execute(self, source):
        self.calls += 1
        return json.dumps({
            'status':'ready',
            'scene':'run',
            'capabilities':{},
            'desiredFeatures':{'invincibility':False},
            'activeFeatures':{'invincibility':False},
            'nextRoomReward':'WeaponUpgrade',
        })
    def detach(self): pass
    def close(self): pass


base = Path(tempfile.mkdtemp(prefix='mgt-diagnostics-readonly-v0190-'))
context = hades2_adapter_context(base/'initialized')
context.data_dir.mkdir(parents=True)
pref_path = context.data_dir/'desired-state.json'
store = Hades2PreferenceStore(pref_path)
prefs = store.defaults()
prefs['invincibility'] = True
store.save(prefs)
file_before = pref_path.read_bytes()

transport = FakeTransport()
adapter = Hades2Adapter(context=context, transport=transport, time_warp_controller=FakeTimeWarpController())
assert adapter.preference_dirty is True
preferences_before = json.loads(json.dumps(adapter.preferences))

# Runtime observation refreshes observable state, but it must not replay
# dirty desired state or persist/capture runtime state.
adapter.observe_runtime()
assert transport.calls == 1
assert adapter.state['desiredFeatures']['invincibility'] is False
assert adapter.preference_dirty is True
assert adapter.preferences == preferences_before
assert pref_path.read_bytes() == file_before

# Even when desired state is otherwise clean, diagnostics may observe a resident
# world one-shot but must never promote it into durable desired state.
adapter.preference_dirty = False
adapter.observe_runtime()
assert transport.calls == 2
assert adapter.state['nextRoomReward'] == 'WeaponUpgrade'
assert 'nextRoomReward' not in adapter.preferences
assert 'nextRoomRewardToken' not in adapter.preferences
assert pref_path.read_bytes() == file_before

# With no durable desired-state at all, a diagnostics/status read must not adopt
# the live Lua configuration and create a new desired-state file.
context = hades2_adapter_context(base/'uninitialized')
context.data_dir.mkdir(parents=True)
transport2 = FakeTransport()
adapter2 = Hades2Adapter(context=context, transport=transport2, time_warp_controller=FakeTimeWarpController())
assert adapter2.preference_initialized is False
adapter2.observe_runtime()
assert adapter2.preference_initialized is False
assert not (context.data_dir/'desired-state.json').exists()

# Runtime observation is a dedicated status-only API rather than a flag that
# mutation callers can opt into.
try:
    adapter2.execute('set_feature', {'feature':'invincibility','value':True}, read_only=True)
except TypeError:
    pass
else:
    raise AssertionError('execute still exposes the ambiguous read_only flag')
assert transport2.calls == 1

print('diagnostics_runtime_observation_v0190_ok')
