import ast
import json
import logging
import sys
import tempfile
from io import StringIO
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'Backend'))
sys.path.insert(0, str(ROOT / 'tests'))

from core.adapter import AdapterError
from games.hades2 import adapter as adapter_module
from games.hades2.schema import TOGGLES
from hades2_adapter_fixture import FakeTimeWarpController, hades2_adapter_context

base = Path(tempfile.mkdtemp(prefix='mgt-connect-profile-'))
context = hades2_adapter_context(base)


class FakeTransport:
    def __init__(self):
        self.pid = None
        self.live = False
        self.last_duration = 0.321
        self.last_attach_profile = {
            'createTarget': 0.010,
            'attachProcess': 0.100,
            'identity': 0.020,
            'symbols': 0.030,
            'resume': 0.040,
            'total': 0.200,
        }

    def alive(self):
        return self.live

    def attach(self, pid):
        self.pid = pid
        self.live = True

    def execute(self, source, **kwargs):
        return json.dumps({
            'status': 'ready',
            'scene': 'run',
            'capabilities': {},
            'desiredFeatures': {key: False for key in TOGGLES},
            'activeFeatures': {},
            'resources': [],
            'rewards': [],
            'stats': {},
            'elements': [],
            **{key: adapter_module.Hades2Adapter._default_preferences()[key]
               for key in ('damageMultiplier', 'moneyMultiplier', 'resourceMultiplier', 'boonRarity')},
        })

    def detach(self):
        self.pid = None
        self.live = False

    def close(self):
        self.detach()

    def create_time_warp_controller(self, helper_path, image_names):
        return FakeTimeWarpController()


transport = FakeTransport()
adapter = adapter_module.Hades2Adapter(context=context, transport=transport, time_warp_controller=FakeTimeWarpController())
adapter.preference_initialized = True
adapter.preference_dirty = False

assert adapter._last_status_boundary_duration == 0.0
assert adapter._last_status_json_duration == 0.0
assert adapter._last_status_localize_duration == 0.0


def fake_scan():
    adapter.state['pid'] = 4242
    adapter.state['status'] = 'disconnected'
    return dict(adapter.state)


adapter.scan = fake_scan

stream = StringIO()
handler = logging.StreamHandler(stream)
root_logger = logging.getLogger()
old_level = root_logger.level
root_logger.setLevel(logging.INFO)
root_logger.addHandler(handler)
try:
    result = adapter.connect()
finally:
    root_logger.removeHandler(handler)
    root_logger.setLevel(old_level)

assert result['status'] == 'ready'
assert result['scene'] == 'run'
assert adapter._last_status_boundary_duration == 0.321
assert adapter._last_status_json_duration >= 0
assert adapter._last_status_localize_duration >= 0

log = stream.getvalue()
assert 'ConnectProfile outcome=ok' in log
for field in (
    'total=', 'scan=', 'attachTotal=', 'createTarget=0.010s',
    'attachProcess=0.100s', 'identity=0.020s', 'symbols=0.030s',
    'resume=0.040s', 'firstStatusTotal=', 'firstLuaBoundary=0.321s',
    'jsonDecode=', 'catalogLocalization=',
):
    assert field in log, field

print('connect_phase_profile_ok')


# A connect attempt that fails before attach/status must not report metrics from
# the previous successful attempt.
adapter._last_status_boundary_duration = 9.0
adapter._last_status_json_duration = 9.0
adapter._last_status_localize_duration = 9.0

def failing_scan():
    raise RuntimeError('simulated scan failure')

adapter.scan = failing_scan
failed_scan_stream = StringIO()
failed_scan_handler = logging.StreamHandler(failed_scan_stream)
root_logger.addHandler(failed_scan_handler)
root_logger.setLevel(logging.INFO)
try:
    try:
        adapter.connect()
    except RuntimeError as error:
        assert 'simulated scan failure' in str(error)
    else:
        raise AssertionError('scan failure unexpectedly succeeded')
finally:
    root_logger.removeHandler(failed_scan_handler)
    root_logger.setLevel(old_level)

assert adapter._last_status_boundary_duration == 0.0
assert adapter._last_status_json_duration == 0.0
assert adapter._last_status_localize_duration == 0.0
failed_log = failed_scan_stream.getvalue()
assert 'ConnectProfile outcome=RuntimeError' in failed_log
assert 'firstLuaBoundary=0.000s' in failed_log
assert 'jsonDecode=0.000s' in failed_log
assert 'catalogLocalization=0.000s' in failed_log

# Reusing a live attachment must not repeat the previous attach phases in
# ConnectProfile. Run the shipped attach method without LLDB to show it.
transport_path = ROOT / 'Modules/hades2/backend/transport.py'
transport_class = next(
    node for node in ast.parse(transport_path.read_text()).body
    if isinstance(node, ast.ClassDef) and node.name == 'Hades2LuaTransport'
)
attach_method = next(
    node for node in transport_class.body if isinstance(node, ast.FunctionDef) and node.name == 'attach'
)
attach_module = ast.fix_missing_locations(ast.Module(body=[ast.ClassDef(
    name='AttachOnly', bases=[], keywords=[], body=[attach_method], decorator_list=[],
)], type_ignores=[]))
attach_namespace = {}
exec(compile(attach_module, str(transport_path), 'exec'), attach_namespace)
reused = attach_namespace['AttachOnly']()
reused.cleanup_pending = False
reused.process, reused.pid = object(), 4242
reused.alive = lambda: True
reused.detach = lambda: (_ for _ in ()).throw(AssertionError('a live attachment was detached'))
reused.last_attach_profile = {'attachProcess': 0.100, 'total': 0.200}
reused.attach(4242)
assert reused.last_attach_profile.get('total') == 0.0, reused.last_attach_profile
assert 'attachProcess' not in reused.last_attach_profile, reused.last_attach_profile

print('connect_phase_profile_failure_paths_ok')


# A status that reaches the LLDB/Lua boundary but returns "waiting" still spent
# real debugger time. ConnectProfile must preserve that boundary duration so a
# manual #4 sample does not report a misleading 0.000s firstLuaBoundary.
class WaitingTransport(FakeTransport):
    def execute(self, source):
        self.last_duration = 2.750
        raise AdapterError('waiting', 'simulated waiting')


waiting_transport = WaitingTransport()
waiting_adapter = adapter_module.Hades2Adapter(context=context, transport=waiting_transport)
waiting_adapter.preference_initialized = True
waiting_adapter.preference_dirty = False


def waiting_scan():
    waiting_adapter.state['pid'] = 4343
    waiting_adapter.state['status'] = 'disconnected'
    return dict(waiting_adapter.state)


waiting_adapter.scan = waiting_scan
waiting_stream = StringIO()
waiting_handler = logging.StreamHandler(waiting_stream)
root_logger.addHandler(waiting_handler)
root_logger.setLevel(logging.INFO)
try:
    waiting_result = waiting_adapter.connect()
finally:
    root_logger.removeHandler(waiting_handler)
    root_logger.setLevel(old_level)

assert waiting_result['status'] == 'waiting'
assert waiting_adapter._last_status_boundary_duration == 2.750
waiting_log = waiting_stream.getvalue()
assert 'ConnectProfile outcome=waiting' in waiting_log
assert 'firstLuaBoundary=2.750s' in waiting_log

print('connect_phase_profile_waiting_ok')


# Background launch attach can reach World::Update before Hades has finished
# publishing its Lua game globals. During the initial connect only, that exact
# bootstrap-not-ready condition is waiting, not an incompatible/disconnect.
class EarlyRuntimeTransport(FakeTransport):
    def execute(self, source):
        self.last_duration = 0.050
        raise AdapterError(
            'lua_error',
            '[string "MacGamingTrainer"]:7: Unsupported game runtime: missing table SessionState',
        )


early_transport = EarlyRuntimeTransport()
early_adapter = adapter_module.Hades2Adapter(context=context, transport=early_transport)
early_adapter.preference_initialized = True
early_adapter.preference_dirty = False


def early_scan():
    early_adapter.state['pid'] = 4444
    early_adapter.state['status'] = 'disconnected'
    return dict(early_adapter.state)


early_adapter.scan = early_scan
early_result = early_adapter.connect()
assert early_result['status'] == 'waiting'
assert early_result['connected'] is True
assert early_transport.alive() is True
assert early_adapter._last_status_boundary_duration == 0.050

print('connect_phase_profile_early_runtime_ok')


# A true target-process launch may attach before Hades has published a usable
# Lua world. The background launch path must be able to attach without spending
# a full World::Update timeout on an immediately-doomed status probe. Readiness
# is supplied later by the existing event-driven run-log signal.
class DeferredProbeTransport(FakeTransport):
    def __init__(self):
        super().__init__()
        self.execute_count = 0

    def execute(self, source):
        self.execute_count += 1
        return super().execute(source)


deferred_transport = DeferredProbeTransport()
deferred_adapter = adapter_module.Hades2Adapter(context=context, transport=deferred_transport)
deferred_adapter.preference_initialized = True
deferred_adapter.preference_dirty = True


def deferred_scan():
    deferred_adapter.state['pid'] = 4545
    deferred_adapter.state['status'] = 'disconnected'
    return dict(deferred_adapter.state)


deferred_adapter.scan = deferred_scan
deferred_stream = StringIO()
deferred_handler = logging.StreamHandler(deferred_stream)
root_logger.addHandler(deferred_handler)
root_logger.setLevel(logging.INFO)
try:
    deferred_result = deferred_adapter.connect(probe_runtime=False)
finally:
    root_logger.removeHandler(deferred_handler)
    root_logger.setLevel(old_level)

assert deferred_transport.alive() is True
assert deferred_transport.execute_count == 0
assert deferred_result['connected'] is True
assert deferred_result['status'] == 'waiting'
assert deferred_result['scene'] == 'loading'
assert deferred_adapter.runtime.allows_process_time_warp() is False
deferred_log = deferred_stream.getvalue()
assert 'ConnectProfile outcome=deferred' in deferred_log
assert 'firstStatusTotal=0.000s' in deferred_log
assert 'firstLuaBoundary=0.000s' in deferred_log

print('connect_phase_profile_deferred_probe_ok')
