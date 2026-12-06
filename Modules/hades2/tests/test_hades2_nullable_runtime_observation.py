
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
from hades2_resident_session_fakes import FakeTimeWarpController, hades2_adapter_context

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
    finally:
        transport.close()

print('hades2_nullable_runtime_observation_ok')
