
import sys
import tempfile
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'Backend'))
sys.path.insert(0, str(ROOT / "tests"))

from games.hades2 import resident_session
from games.hades2.adapter import Hades2Adapter
from games.hades2.preferences import Hades2PreferenceStore
from games.hades2.resident_session import Hades2ResidentSession
from hades2_lua_observation_fixture import LuaObservationTransport
from hades2_adapter_fixture import FakeTimeWarpController, hades2_adapter_context

with tempfile.TemporaryDirectory(prefix='mgt-vital-lock-observation-') as temporary, \
     patch.object(resident_session, 'localize_catalog', side_effect=lambda payload: payload):
    context = hades2_adapter_context(Path(temporary))
    transport = LuaObservationTransport()
    try:
        adapter = Hades2Adapter(context=context, resident_session=Hades2ResidentSession(transport, bootstrap=''),
                                time_warp_controller=FakeTimeWarpController())
        transport.evaluate("""
            Damage = function(hero, args)
                hero.Health = math.max(args.MinHealth or 0, hero.Health - args.DamageAmount)
            end
            SacrificeHealth = function() end
            ManaDelta = function(delta) CurrentRun.Hero.Mana = CurrentRun.Hero.Mana + delta end
        """)
        adapter.execute('status', {})
        for vital, feature in [('health', 'infiniteHealth'), ('mana', 'infiniteMana')]:
            for lock_first in (True, False):
                adapter.execute('set_vital', {'vital': vital, 'field': 'current', 'value': 31})
                lock = ('lock_vital', {'vital': vital, 'locked': True})
                enable = ('set_feature', {'feature': feature, 'value': True})
                for command, fields in ([lock, enable] if lock_first else [enable, lock]):
                    state = adapter.execute(command, fields)
                assert state[vital + 'Locked'] and state['activeFeatures'][feature]
                transport.evaluate('UpdateTimers(0)')
                captured = adapter.observe_runtime()[vital]
                assert captured == (50 if vital == 'mana' and not lock_first else 31), (vital, lock_first, captured)
                state = adapter.execute('set_vital', {'vital': vital, 'field': 'current', 'value': 19})
                assert state[vital] == 19 and adapter.preferences['vitalLocks'][vital]['current'] == 19
                if vital == 'health':
                    transport.evaluate('Damage(CurrentRun.Hero, { DamageAmount = 8 }); assert(CurrentRun.Hero.Health == 19)')
                else:
                    transport.evaluate('ManaDelta(-8); assert(CurrentRun.Hero.Mana == 50)')
                transport.evaluate('UpdateTimers(0)')
                assert adapter.observe_runtime()[vital] == 19, 'timer did not reapply the fixed target'
                if lock_first:
                    state = adapter.execute('set_feature', {'feature': feature, 'value': False})
                    assert state[vital + 'Locked'] and not state['activeFeatures'][feature] and state[vital] == 19
                    adapter.execute('lock_vital', {'vital': vital, 'locked': False})
                else:
                    state = adapter.execute('lock_vital', {'vital': vital, 'locked': False})
                    assert not state[vital + 'Locked'] and state['activeFeatures'][feature]
                    adapter.execute('set_feature', {'feature': feature, 'value': False})

        adapter.execute('lock_vital', {'vital': 'health', 'locked': True})
        state = adapter.execute('set_vital', {'vital': 'health', 'field': 'current', 'value': 200})
        assert state['health'] == 100, 'requested 200 overwrote native clamped health 100'
        assert adapter.preferences['vitalLocks']['health'] == {'current': 100, 'max': 100}
        state = adapter.execute('set_vital', {'vital': 'health', 'field': 'max', 'value': 40})
        assert state['health'] == 40 and state['maxHealth'] == 40
        assert adapter.preferences['vitalLocks']['health'] == {'current': 40, 'max': 40}
        transport.evaluate('UpdateTimers(0)')
        assert adapter.observe_runtime()['health'] == 40

        transport.evaluate('CurrentRun.Hero.Mana = 30; CurrentRun.Hero.ReservedMana = 20')
        adapter.execute('lock_vital', {'vital': 'mana', 'locked': True})
        state = adapter.execute('set_vital', {'vital': 'mana', 'field': 'current', 'value': 100})
        assert state['mana'] == 30 and state['availableMana'] == 30
        assert adapter.preferences['vitalLocks']['mana'] == {'current': 30, 'max': 50}
        state = adapter.execute('set_vital', {'vital': 'mana', 'field': 'max', 'value': 25})
        assert state['mana'] == 5 and state['availableMana'] == 5
        assert adapter.preferences['vitalLocks']['mana'] == {'current': 5, 'max': 25}

        # Changing the native reservation can reduce an attainable lock. Replay
        # confirms and persists the normalized result from the actual batch.
        transport.evaluate('CurrentRun.Hero.ReservedMana = 24; UpdateTimers(0)')
        adapter.preference_dirty = True
        state = adapter.execute('status', {})
        assert state['mana'] == 1 and not adapter.preference_dirty
        assert adapter.preferences['vitalLocks']['mana'] == {'current': 1, 'max': 25}

        adapter.disconnect()
        adapter.scan = lambda: adapter.state.update(pid=4242)
        adapter.connect()
        assert not adapter.preference_dirty
        persisted, initialized = adapter.preference_store.load()
        assert initialized and persisted['vitalLocks'] == adapter.preferences['vitalLocks']
        adapter.execute('lock_vital', {'vital': 'health', 'locked': False})
        assert 'health' not in adapter.preferences['vitalLocks']
        adapter.preferences['vitalLocks']['health'] = {'current': 30, 'max': 60}
        adapter.preference_dirty = True
        adapter.preference_store.save(adapter.preferences)
        state = adapter.execute('set_vital', {'vital': 'health', 'field': 'current', 'value': 200})
        assert state['health'] == 40
        assert adapter.runtime.observe_status().payload['healthLocked'] is False
        assert adapter.preferences['vitalLocks']['health'] == {'current': 40, 'max': 60}
        adapter.execute('status', {})
        assert not adapter.preference_dirty
        assert adapter.preferences['vitalLocks']['health'] == {'current': 40, 'max': 60}
    finally:
        transport.close()

normalized = Hades2PreferenceStore.normalize({'vitalLocks': {
    'health': {'current': 200, 'max': 100}, 'mana': {'current': 80, 'max': 50},
}})
assert normalized['vitalLocks'] == {
    'health': {'current': 100, 'max': 100}, 'mana': {'current': 50, 'max': 50},
}
print('hades2_vital_lock_observation_ok')
