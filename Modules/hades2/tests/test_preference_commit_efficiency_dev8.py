import json
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'Backend'))
sys.path.insert(0, str(ROOT / 'tests'))

from games.hades2.adapter import Hades2Adapter
from hades2_resident_session_fakes import FakeResidentSession
from hades2_adapter_fixture import FakeTimeWarpController, hades2_adapter_context

base = Path(tempfile.mkdtemp(prefix='mgt-dev8-pref-commit-'))
context = hades2_adapter_context(base)
session = FakeResidentSession({
    'status':'ready', 'scene':'run',
    'capabilities':{'setFeature':True},
    'desiredFeatures':{}, 'activeFeatures':{}, 'dormantFeatures':{},
    'featureErrors':{}, 'resources':[], 'elements':[], 'stats':{},
    'boonRarity':{}, 'gatheringProbabilities':{}, 'chaosGateProbability':None,
}, pid=123)
adapter = Hades2Adapter(
    context=context,
    resident_session=session,
    time_warp_controller=FakeTimeWarpController(),
)
adapter.state.update(status='ready', connected=True, capabilities={'setFeature':True})

save_count = 0
original_save = adapter.preference_store.save
def counted_save(preferences):
    global save_count
    save_count += 1
    return original_save(preferences)
adapter.preference_store.save = counted_save

# Durable preference edits fsync exactly once before crossing the Lua boundary.
# A world one-shot is session-only and must cross with zero preference writes.
save_count = 0
adapter.set_desired('invincibility', True)
assert save_count == 1, save_count
assert json.loads((context.data_dir/'desired-state.json').read_text())['invincibility'] is True

save_count = 0
adapter.set_boon_rarity_desired({'target':'Epic','multiplier':100,'forceLegendary':True,'forceDuo':False})
assert save_count == 1, save_count
assert json.loads((context.data_dir/'desired-state.json').read_text())['boonRarity']['forceLegendary'] is True

save_count = 0
adapter.dispatch(
    'apply_world_exit',
    {'doorToken':'exit:test:1','room':'combat','reward':'WeaponUpgrade'},
    'world-exit-once',
)
assert save_count == 0, save_count
persisted = json.loads((context.data_dir/'desired-state.json').read_text())
assert 'nextRoomReward' not in persisted and 'nextRoomRewardToken' not in persisted

# Programming/schema failures after the durable commit are surfaced instead of
# being misreported as a normal deferred transport application.
original_execute = adapter.execute
def broken_execute(*args, **kwargs):
    raise ValueError('decode bug')
adapter.execute = broken_execute
save_count = 0
try:
    adapter.set_desired('infiniteHealth', True)
except ValueError as error:
    assert str(error) == 'decode bug'
else:
    raise AssertionError('non-transport desired apply error was hidden')
assert save_count == 1
adapter.execute = original_execute

print('preference_commit_efficiency_dev8_ok')
