"""LLDB boundary evidence reaches stderr before protective termination."""
MGT_TEST_OWNER = "hades"

from contextlib import redirect_stderr
import io
import json
from pathlib import Path
import sys
import types
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'Backend'))

from core.adapter import AdapterError  # noqa: E402
from games.hades.adapter import HadesAdapter  # noqa: E402
from games.hades.lldb_worker import HadesLLDBWorker  # noqa: E402
from games.hades.operation_budgets import EXPRESSION_TIMEOUT_MICROSECONDS  # noqa: E402


class Error:
    def __init__(self, failed=False):
        self.failed = failed

    def Fail(self):
        return self.failed

    def Success(self):
        return not self.failed

    def __str__(self):
        return 'Expression execution was interrupted: breakpoint 37.'


class Options:
    def __getattr__(self, name):
        return lambda *args: None


fake_lldb = types.SimpleNamespace(
    SBError=Error,
    SBExpressionOptions=Options,
    eStateStopped=5,
    eStateRunning=6,
    eStateExited=10,
    eStateDetached=9,
    eStateInvalid=0,
    eStopReasonNone=1,
    eStopReasonBreakpoint=3,
    eStopReasonSignal=5,
    ePermissionsReadable=1,
    ePermissionsWritable=2,
    eLanguageTypeC_plus_plus=4,
)
with patch.dict(sys.modules, {'lldb': fake_lldb}), patch('subprocess.check_output', return_value=''):
    from games.hades import transport as module


class Breakpoint:
    def __init__(self, identifier, *, internal=False, valid=True):
        self.identifier, self.internal, self.valid = identifier, internal, valid
        self.enabled = True

    def GetID(self):
        return self.identifier

    def IsValid(self):
        return self.valid

    def IsEnabled(self):
        return self.enabled

    def IsInternal(self):
        return self.internal

    def SetEnabled(self, enabled):
        self.enabled = enabled


class Thread:
    def __init__(self, process, identifier=10):
        self.process, self.identifier = process, identifier
        self.reason = fake_lldb.eStopReasonBreakpoint
        self.breakpoint_ids = [37]

    def GetThreadID(self):
        return self.identifier

    def GetName(self):
        return 'MainThread'

    def GetStopReason(self):
        return self.reason

    def GetStopReasonDataCount(self):
        return 2 * len(self.breakpoint_ids)

    def GetStopReasonDataAtIndex(self, index):
        return self.breakpoint_ids[index // 2] if index % 2 == 0 else 1

    def GetFrameAtIndex(self, index):
        return self

    def EvaluateExpression(self, expression, options):
        self.process.events.append('evaluate')
        self.process.clock[0] += 1.25
        self.breakpoint_ids = self.process.interrupt_ids
        return types.SimpleNamespace(GetError=lambda: Error(self.process.interrupted), GetValueAsSigned=lambda: 0)


class Process:
    def __init__(self, phase, interrupt_ids):
        self.phase, self.interrupt_ids = phase, interrupt_ids
        self.phase_read_error = False
        self.interrupted = True
        self.events = []
        self.clock = [0.0]
        self.state = fake_lldb.eStateRunning
        self.stop_id = 0
        self.threads = [Thread(self)]

    def __iter__(self):
        return iter(self.threads)

    def GetNumThreads(self):
        return len(self.threads)

    def GetThreadAtIndex(self, index):
        return self.threads[index]

    def GetState(self):
        return self.state

    def GetStopID(self):
        return self.stop_id

    def Stop(self):
        self.events.append('stop')
        self.state = fake_lldb.eStateStopped
        return Error()

    def Continue(self):
        self.events.append('resume')
        self.stop_id += 1
        self.state = fake_lldb.eStateStopped
        return Error()

    def Kill(self):
        self.events.append('kill')
        self.state = fake_lldb.eStateExited
        return Error()

    def AllocateMemory(self, *args):
        return 1000

    def DeallocateMemory(self, address):
        self.events.append('free')

    def WriteMemory(self, address, value, error):
        return len(value)

    def ReadMemory(self, address, size, error):
        if address < 1000:
            return b'\x01'
        error.failed = self.phase_read_error
        return self.phase

    def ReadPointerFromMemory(self, address, error):
        return 123

    def ReadCStringFromMemory(self, address, size, error):
        return '{}'


def fixture(phase=b'\x01', interrupt_ids=(37,)):
    process = Process(phase, list(interrupt_ids))
    breakpoints = {37: Breakpoint(37), 48: Breakpoint(48, internal=True), 49: Breakpoint(49)}
    transport = module.HadesLuaTransport.__new__(module.HadesLuaTransport)
    transport.pid = 42
    transport._tainted_pid = transport._unsafe_vm_pid = None
    transport.focus_original = None
    transport.addresses = {
        name: index + 100
        for index, name in enumerate(
            (
                '_ZN3sgg13ConfigOptions20RequireFocusToUpdateE',
                '_ZN3sgg3App6UpdateEf',
                '_ZN3sgg13ScriptManager13LUA_INTERFACEE',
                'lua_gettop',
                'luaL_loadbufferx',
                'lua_pcallk',
                'lua_tolstring',
                'lua_settop',
            )
        )
    }
    transport.process = process
    transport.target = types.SimpleNamespace(
        BreakpointCreateByAddress=lambda address: breakpoints[37],
        FindBreakpointByID=lambda identifier: breakpoints.get(identifier, Breakpoint(identifier, valid=False)),
        DeleteAllBreakpoints=lambda: process.events.append('delete'),
    )
    transport._drain = lambda: None
    # The real boundary/stop executes. Cleanup resume is observed without
    # waiting for a real target; no attach, game launch, or save read occurs.
    resume = transport._resume

    def observe_resume(deadline, *, breakpoint_expected=False):
        if breakpoint_expected:
            return resume(deadline, breakpoint_expected=True)
        process.events.append('resume')
        process.state = fake_lldb.eStateRunning

    transport._resume = observe_resume
    return transport, process


def capture_failure(transport, process, params=None):
    worker = HadesLLDBWorker(transport)

    class BeforeCleanupOutput(io.StringIO):
        def write(self, value):
            assert 'kill' not in process.events and 'free' not in process.events
            return super().write(value)

    output = BeforeCleanupOutput()
    with redirect_stderr(output), patch.object(module.time, 'monotonic', side_effect=lambda: process.clock[0]):
        try:
            worker.dispatch(
                'spawn_reward',
                params
                or {
                    'requestId': 'host-request-759',
                    'roomId': 'generation:run:room:7',
                    'reward': 'AthenaUpgrade',
                    'target': {'heroId': 'generation:hero:1'},
                    'unrelated': '/private/saves/secret',
                },
            )
        except AdapterError as error:
            assert error.code == 'outcome_unknown', error
        else:
            raise AssertionError('interrupted expression reported success')
    lines = output.getvalue().splitlines()
    assert len(lines) == 1 and lines[0].startswith('LLDBBoundary '), lines
    return json.loads(lines[0][len('LLDBBoundary ') :]), output.getvalue()


transport, process = fixture()
event, raw = capture_failure(transport, process)
assert event['request_id'] == 'host-request-759' and event['operation'] == 'spawn_reward'
assert event['command_id'] and event['stage'] == 'submit'
assert event['room_id'] == 'generation:run:room:7' and event['reward_id'] == 'AthenaUpgrade'
assert event['phase'] == 1 and event['phase_observation'] == 'memory'
assert (
    event['expression_elapsed_ms'] == 1250 and event['expression_timeout_ms'] == EXPRESSION_TIMEOUT_MICROSECONDS / 1000
)
assert event['boundary_breakpoint'] == {'id': 37, 'enabled': False, 'owner': 'app_update'}
assert event['reported_breakpoint'] == {'id': 37, 'location_id': None, 'enabled': False, 'owner': 'app_update'}
assert event['threads'][0]['stop_reason'] == fake_lldb.eStopReasonBreakpoint
assert event['threads'][0]['breakpoints'] == [{'id': 37, 'location_id': 1, 'enabled': False, 'owner': 'app_update'}]
assert event['vm_interrupted'] is True and event['outcome'] == 'outcome_unknown'
assert 'secret' not in raw and 'lua_pcallk' not in raw and '/private' not in raw
assert process.events == ['stop', 'resume', 'evaluate', 'kill'], process.events
try:
    transport.execute('return "{}"', mutating=True)
except AdapterError as error:
    assert error.code == 'restart_required'
else:
    raise AssertionError('unknown outcome was replayed')
assert process.events.count('evaluate') == 1 and process.events.count('kill') == 1

for phase, expected, interrupted in ((b'\x00', 0, False), (b'\x02', 2, False), (b'\x07', None, True)):
    transport, process = fixture(phase, (48, 49, 99))
    event, _raw = capture_failure(transport, process)
    assert event['phase'] == expected and event['vm_interrupted'] is interrupted
    assert [row['owner'] for row in event['threads'][0]['breakpoints']] == ['lldb_internal', 'other', 'unknown']
    assert process.events.count('kill') == int(interrupted)

transport, process = fixture(b'\x00')
process.phase_read_error = True
event, _raw = capture_failure(transport, process)
assert event['phase'] is None and event['phase_observation'] == 'unreadable' and event['vm_interrupted']
assert process.events[-1] == 'kill'

# The evaluator's reported stop remains explicit even if LLDB has unwound the
# thread back to its earlier stop state. It is not inferred from that state.
transport, process = fixture(interrupt_ids=())
event, _raw = capture_failure(transport, process)
assert event['threads'][0]['breakpoints'] == [] and event['reported_breakpoint']['id'] == 37

# Metadata and native collections have fixed bounds. No raw request, filename,
# thread name, frame, expression, result, or native error text enters the record.
transport, process = fixture(interrupt_ids=tuple(range(37, 137)))
process.threads += [Thread(process, identifier) for identifier in range(11, 51)]
event, raw = capture_failure(
    transport,
    process,
    {
        'requestId': 'private-request-' * 20,
        'roomId': '/private/saves/secret\nline',
        'reward': 'AthenaUpgrade',
        'target': {'heroId': 'generation:hero:1'},
    },
)
assert event['request_id'] == event['command_id'] and event['room_id'] is None
assert 'private' not in raw and 'secret' not in raw and len(raw) < 8192
assert len(event['threads']) == 8 and event['threads_truncated']
assert len(event['threads'][0]['breakpoints']) == 4 and event['threads'][0]['breakpoints_truncated']

transport, process = fixture()
process.threads[0].GetThreadID = lambda: (_ for _ in ()).throw(RuntimeError('private native failure'))
event, raw = capture_failure(transport, process)
assert event['threads'] == [] and 'private' not in raw and process.events[-1] == 'kill'


class UnavailableStderr:
    def write(self, value):
        raise OSError('closed stderr')


transport, process = fixture()
with redirect_stderr(UnavailableStderr()), patch.object(module.time, 'monotonic', side_effect=lambda: process.clock[0]):
    try:
        HadesLLDBWorker(transport).dispatch(
            'spawn_reward',
            {
                'roomId': 'generation:run:room:7',
                'reward': 'AthenaUpgrade',
                'target': {'heroId': 'generation:hero:1'},
            },
        )
    except AdapterError as error:
        assert error.presentation == 'hades.error.luaInterrupted'
assert process.events[-1] == 'kill', 'diagnostic output failure suppressed protective termination'

# Successful expression evidence is explicitly pre-cleanup, and a completed
# dispatch must not leave its room/reward/request context on the next call.
transport, process = fixture(b'\x02')
process.interrupted = False
output = io.StringIO()
with redirect_stderr(output), patch.object(module.time, 'monotonic', side_effect=lambda: process.clock[0]):
    assert transport.execute('return "{}"') == {}
event = json.loads(output.getvalue().removeprefix('LLDBBoundary '))
assert event['phase'] == 2 and event['phase_observation'] == 'expression_return' and event['outcome'] == 'returned'
assert event.get('room_id') is None and event.get('reward_id') is None and event.get('request_id') is None
assert not event['vm_interrupted'] and 'kill' not in process.events

transport, process = fixture()
process.threads[0].reason = fake_lldb.eStopReasonSignal
output = io.StringIO()
with redirect_stderr(output), patch.object(module.time, 'monotonic', side_effect=lambda: process.clock[0]):
    try:
        transport.execute('return "{}"')
    except AdapterError as error:
        assert error.code == 'unexpected_stop'
    else:
        raise AssertionError('unexpected native stop admitted Lua')
event = json.loads(output.getvalue().removeprefix('LLDBBoundary '))
assert event['phase'] is None and event['phase_observation'] == 'not_attempted'
assert event['expression_elapsed_ms'] is None and event['outcome'] == 'unexpected_stop'
assert event['threads'][0]['stop_reason'] == fake_lldb.eStopReasonSignal
assert 'evaluate' not in process.events and 'kill' not in process.events

# Host correlation is handed to the worker without changing world arguments.
captured = []


class Runtime:
    def command(self, method, params):
        captured.append((method, params))
        raise AdapterError('outcome_unknown', 'hades.error.outcomeUnknown')


adapter = HadesAdapter.__new__(HadesAdapter)
adapter.connected, adapter.features, adapter.runtime = True, {}, Runtime()
try:
    adapter.dispatch(
        'spawn_reward',
        {
            'roomId': 'generation:run:room:7',
            'reward': 'AthenaUpgrade',
            'target': {'heroId': 'generation:hero:1'},
        },
        'host-request-759',
    )
except AdapterError as error:
    assert error.code == 'outcome_unknown'
assert captured[0][1]['requestId'] == 'host-request-759'

print('hades_lldb_boundary_diagnostics_ok')
