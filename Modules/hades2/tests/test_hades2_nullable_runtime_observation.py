
import sys
import tempfile
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'Backend'))
sys.path.insert(0, str(ROOT / "tests"))

from games.hades2 import resident_session
from games.hades2.adapter import Hades2Adapter
from games.hades2.resident_session import Hades2ResidentSession
from hades2_lua_observation_fixture import LuaObservationTransport
from hades2_adapter_fixture import FakeTimeWarpController, hades2_adapter_context

with tempfile.TemporaryDirectory(prefix='mgt-nullable-observation-') as temporary, \
     patch.object(resident_session, 'localize_catalog', side_effect=lambda payload, **_kwargs: payload):
    context = hades2_adapter_context(Path(temporary))
    transport = LuaObservationTransport()
    try:
        adapter = Hades2Adapter(context=context, resident_session=Hades2ResidentSession(transport, bootstrap=''),
                                time_warp_controller=FakeTimeWarpController())
        transport.evaluate("CurrentRun.Hero.Traits = { { Slot = 'Spell', PreEquipWeapons = { 'HexWeapon' } } }")
        first = adapter.observe_runtime()
        assert first['spellChargeCost'] == 20
        assert "boons" not in first and "rewards" not in first
        catalog = adapter.catalog(first["catalogGeneration"])
        assert "boons" in catalog and "rewards" in catalog
        transport.evaluate('CurrentRun.Hero.Traits = {}')
        raw = adapter.runtime.observe_status({'includeCatalogs': False}).payload
        assert 'spellChargeCost' in raw and raw['spellChargeCost'] is None, 'absent Hex omitted its nullable cost'
        assert 'boons' not in raw and 'rewards' not in raw
        assert 'nextRoomReward' not in raw
        assert 'nextOccurrenceTarget' not in raw
        assert 'worldActions' in raw and isinstance(raw['worldActions'], dict)
        assert isinstance(raw['worldActions'].get('exits'), list)
        assert 'lastAction' in raw and raw['lastAction'] is None
        assert 'currentRunTraitsReason' in raw
        adapter._merge_resident_reply(adapter.runtime.observe_status({'includeCatalogs': False}))
        assert adapter.state['spellChargeCost'] is None
        assert 'boons' not in adapter.state and 'rewards' not in adapter.state
        assert adapter.catalog(first['catalogGeneration']) == catalog
        adapter.dispatch('list_profiles', {}, 'profiles')
        assert adapter.state['spellChargeCost'] is None and adapter.state['scene'] == 'run'

        # Reload keeps a previous Hero table through the native ObjectId
        # retirement. Its old numeric fields must not survive as live samples.
        transport.evaluate("""
          observedRun = CurrentRun
          CurrentRun.Hero.Health = 77
          CurrentRun.Hero.HealthBuffer = 12
          CurrentRun.SpellCharge = 19
          GameState.Resources.Money = 21
        """)
        live = adapter.observe_runtime()
        assert live['health'] == 77 and live['armor'] == 12 and live['spellCharge'] == 19
        transport.evaluate('CurrentRun.Hero.ObjectId = nil')
        unbound = adapter.observe_runtime()
        hero_metrics = ('health', 'maxHealth', 'mana', 'maxMana', 'availableMana', 'totalMaxMana',
                        'armor', 'spellCharge', 'spellChargeCost')
        assert {key: unbound[key] for key in hero_metrics} == dict.fromkeys(hero_metrics)
        assert not unbound['capabilities']['setHealth'] and not unbound['capabilities']['setSpellCharge']
        assert unbound['rerolls'] == live['rerolls'] and unbound['money'] == 21, (
            'retiring Hero must not invalidate independently owned run/inventory values'
        )

        transport.evaluate('CurrentRun = nil; CurrentHubRoom = {}')
        hub = adapter.observe_runtime()
        assert all(hub[key] is None for key in (*hero_metrics, 'rerolls'))
        assert hub['money'] == 21 and hub['capabilities']['setResource']
        transport.evaluate('CurrentHubRoom = nil')
        menu = adapter.observe_runtime()
        assert menu['money'] is None and not menu['capabilities']['setResource']

        # A real zero, including native nil-means-zero armor and Money for
        # bound owners, is still a visible observation.
        transport.evaluate("""
          CurrentRun = observedRun
          CurrentRun.Hero.ObjectId = 2
          CurrentRun.Hero.Health = 0
          CurrentRun.Hero.Mana = 0
          CurrentRun.Hero.HealthBuffer = nil
          CurrentRun.SpellCharge = 0
          CurrentRun.NumRerolls = 0
          GameState.Resources.Money = nil
        """)
        zero = adapter.observe_runtime()
        assert all(zero[key] == 0 for key in ('health', 'mana', 'armor', 'spellCharge', 'rerolls', 'money'))
        assert zero['maxHealth'] == 100 and zero['availableMana'] == 50
        transport.evaluate('CurrentRun.Hero.Mana = nil; CurrentRun.Hero.MaxMana = nil; CurrentRun.SpellCharge = nil')
        sparse = adapter.observe_runtime()
        assert all(sparse[key] is None for key in ('mana', 'maxMana', 'availableMana', 'totalMaxMana', 'spellCharge'))
        assert sparse['health'] == 0 and sparse['armor'] == 0 and sparse['rerolls'] == 0

        # A preference-less Host can adopt an already resident session. Use
        # the saved targets, not NULL or a fabricated zero from its first poll
        # while all owners are temporarily absent.
        transport.evaluate('CurrentRun = nil; CurrentHubRoom = nil')
        adapter.runtime.reconcile([
            ('stage_desired_locks', {
                'statLocks': {},
                'vitalLocks': {'health': {'current': 35, 'max': 90}, 'armor': {'current': 8}},
                'resourceLocks': {'Money': 24},
                'elementLocks': {},
                'rerollsLock': 3,
            }),
        ])
        fresh = Hades2Adapter(
            context=hades2_adapter_context(Path(temporary) / 'fresh'),
            resident_session=Hades2ResidentSession(transport, bootstrap=''),
            time_warp_controller=FakeTimeWarpController(),
        )
        assert not fresh.preference_initialized
        adopted = fresh.execute('status', {})
        assert adopted['desiredLocks']['vitals'] == {'health': {'current': 35, 'max': 90}, 'armor': {'current': 8}}
        assert adopted['desiredLocks']['resources']['Money'] == 24
        assert adopted['desiredLocks']['rerolls'] == 3
        assert all(adopted[key] is None for key in ('health', 'maxHealth', 'armor', 'money', 'rerolls'))
        persisted, initialized = fresh.preference_store.load()
        assert initialized and persisted['vitalLocks'] == adopted['desiredLocks']['vitals']
        assert persisted['resourceLocks']['Money'] == 24 and persisted['rerollsLock'] == 3
    finally:
        transport.close()

print('hades2_nullable_runtime_observation_ok')
