import hashlib
import json
import re
import sys
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'Backend'))
sys.path.insert(0, str(ROOT / 'tests'))

from games.hades2.adapter import Hades2Adapter
from games.hades2.config import LUA_TRANSPORT_RESULT_LIMIT_BYTES, LUA_TRANSPORT_SOURCE_LIMIT_BYTES
from games.hades2.resident_session import Hades2ResidentSession
from hades2_resident_session_fakes import FakeResidentSession
from hades2_adapter_fixture import FakeTimeWarpController, hades2_adapter_context

base = Path(tempfile.mkdtemp(prefix='mgt-runtime-boundary-dev8-'))
context = hades2_adapter_context(base)
runtime_source = (ROOT / 'Modules/hades2/backend/runtime/hades.lua').read_text()


class FakeTransport:
    def __init__(self):
        self.pid = 4242
        self.last_duration = 0.001
        self.last_expression_duration = 0.0
        self.tainted = False
        self.sources = []

    def alive(self): return True
    def attach(self, pid): self.pid = pid
    def detach(self): pass
    def close(self): pass

    def execute(self, source):
        self.sources.append(source)
        payload = {
            'status': 'ready',
            'scene': 'run',
            'capabilities': {},
            'desiredFeatures': {},
            'activeFeatures': {},
            'dormantFeatures': {},
            'featureSupport': {},
            'featureErrors': {},
            'boonRarity': {
                'target': 'Epic', 'multiplier': 100.0,
                'forceLegendary': False, 'forceDuo': False,
            },
            'resources': [], 'elements': [], 'stats': {},
        }
        return json.dumps(payload)


# Bootstrap/catalog source-shape and boundary size are resident-session concerns.
transport = FakeTransport()
session = Hades2ResidentSession(transport, bootstrap=runtime_source)

first_reply = session.status()
assert session.allows_process_time_warp() is True
assert 'rewards' not in first_reply.payload and 'boons' not in first_reply.payload
assert len(transport.sources) == 1
first_source_bytes = len(transport.sources[0].encode('utf-8'))
assert first_source_bytes <= LUA_TRANSPORT_SOURCE_LIMIT_BYTES, (
    f'fresh resident bootstrap exceeds transport source cap: {first_source_bytes}'
)
# The Python result page and the native mailbox result buffer are one protocol
# limit; read the native side from its owner instead of freezing a number.
mailbox_capacity = re.search(
    r"#define MGT_MAILBOX_RESULT_CAPACITY UINT32_C\((\d+)\)",
    (ROOT / "Native/CommandMailbox/MailboxProtocol.h").read_text(encoding="utf-8"),
)
assert mailbox_capacity, "native mailbox result capacity is not declared"
assert LUA_TRANSPORT_RESULT_LIMIT_BYTES == int(mailbox_capacity.group(1))
revision = hashlib.sha256(runtime_source.encode("utf-8")).hexdigest()
assert revision in transport.sources[0]
assert '["includeCatalogs"]=false' in transport.sources[0]

second_reply = session.status()
assert len(transport.sources) == 2
assert len(transport.sources[1].encode('utf-8')) < 2_000
assert revision not in transport.sources[1]
assert '["includeCatalogs"]=false' in transport.sources[1]
assert 'rewards' not in second_reply.payload and 'boons' not in second_reply.payload


# Independent catalog replies must not populate or reserialize the status state.
status_payloads = [
    {
        'status': 'ready', 'scene': 'run', 'capabilities': {},
        'desiredFeatures': {}, 'activeFeatures': {}, 'dormantFeatures': {},
        'featureSupport': {}, 'featureErrors': {}, 'boonRarity': {},
        'gatheringProbabilities': {}, 'chaosGateProbability': None,
        'resources': [], 'elements': [], 'stats': {},
    },
    {
        'status': 'ready', 'scene': 'run', 'capabilities': {},
        'desiredFeatures': {}, 'activeFeatures': {}, 'dormantFeatures': {},
        'featureSupport': {}, 'featureErrors': {}, 'boonRarity': {},
        'gatheringProbabilities': {}, 'chaosGateProbability': None,
        'resources': [], 'elements': [], 'stats': {},
    },
]


def status_handler(fake, record):
    assert record['kind'] == 'status'
    return status_payloads.pop(0)


adapter_session = FakeResidentSession(handler=status_handler, pid=4242)
adapter = Hades2Adapter(
    context=context,
    resident_session=adapter_session,
    time_warp_controller=FakeTimeWarpController(),
)
adapter_session.catalog_payload = {
    'boons': [{'id': 'ZeusUpgrade', 'name': 'Zeus'}],
    'rewards': [{'id': 'RoomMoneyDrop', 'name': 'Gold'}],
    'catalogGeneration': adapter_session.catalog_generation,
}
adapter.preference_initialized = True
adapter.preference_dirty = False
first = adapter.execute('status', {})
catalog = adapter.catalog(first['catalogGeneration'])
assert catalog['rewards'][0]['id'] == 'RoomMoneyDrop'
second = adapter.execute('status', {})
assert 'rewards' not in first and 'rewards' not in second
assert adapter.catalog(second['catalogGeneration'])['boons'][0]['id'] == 'ZeusUpgrade'


print('runtime_boundary_efficiency_dev8_ok')
