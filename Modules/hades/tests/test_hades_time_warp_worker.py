"""Hades I Time Warp uses engine-global sgg::App::TimeScale and resets before detach."""

from io import StringIO
import json
from pathlib import Path
import struct
import sys
from tempfile import TemporaryDirectory
from types import SimpleNamespace
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'Backend'))
from core.adapter import AdapterError
from core.sidecar import SidecarTerminalError
from games.hades import time_warp_worker
from games.hades.client import HadesRuntimeClient
from games.hades.direct_mailbox import DirectHadesSidecar, _SidecarTimeWarp
from games.hades.recovery import HadesRecoveryJournal
from games.hades.time_warp_worker import HadesTimeWarpWorker, error_payload
from games.hades.simulation_time_warp import (
    APP_ACCUMULATOR_OFFSET,
    APP_INSTANCE_SYMBOL,
    APP_TIME_SCALE_OFFSET,
    APP_USE_FIXED_STEP_OFFSET,
    AUTO_RESET_SYMBOL,
    HadesSimulationTimeWarp,
    NO_FIXED_STEP_SYMBOL,
)


class FakeTransport:
    pid = 42
    tainted = False

    def __init__(self):
        self.attached = True
        self.detaches = 0

    def alive(self):
        return self.attached

    def detach(self):
        self.detaches += 1
        self.attached = False

    def close(self):
        self.detach()


class FakeTimeWarp:
    def __init__(self):
        self.speed = 1.0
        self.events = []
        self.failure = None

    def current_speed(self):
        self.events.append(('current', None))
        if self.failure:
            raise self.failure
        return self.speed

    def set_speed(self, value):
        self.events.append(('set', value))
        if self.failure:
            raise self.failure
        self.speed = value
        return value

    def reset(self):
        self.events.append(('reset', None))
        if self.failure:
            raise self.failure
        self.speed = 1.0
        return self.speed


class MemoryTransport:
    pid = 42
    APP_PTR = 0x200000

    def __init__(self):
        self.attached = True
        self.tainted = False
        self.cleanup_pending = False
        self.vm_interrupted = False
        self.detaches = 0
        self.addresses = {
            APP_INSTANCE_SYMBOL: 0x100000,
            AUTO_RESET_SYMBOL: 0x100010,
            NO_FIXED_STEP_SYMBOL: 0x100020,
        }
        self.memory = {
            0x100010: bytearray(b'\x00'),
            0x100020: bytearray(b'\x00'),
            self.APP_PTR + APP_USE_FIXED_STEP_OFFSET: bytearray(b'\x01'),
            self.APP_PTR + APP_ACCUMULATOR_OFFSET: bytearray(struct.pack('<f', 0.0)),
            self.APP_PTR + APP_TIME_SCALE_OFFSET: bytearray(struct.pack('<f', 1.0)),
        }
        self.writes = []

    def alive(self):
        return self.attached

    def stop(self, deadline):
        pass

    def resume(self, deadline):
        pass

    def read_pointer(self, address):
        return self.APP_PTR

    def read_memory(self, address, size):
        return bytes(self.memory[address])

    def write_memory(self, address, data):
        self.writes.append((address, bytes(data)))
        self.memory[address] = bytearray(data)

    def detach(self):
        self.detaches += 1
        self.attached = False

    def close(self):
        self.detach()


class SpeedOnlyMemoryTransport(MemoryTransport):
    def attach(self, pid, executable, *, prepare_mailbox):
        assert (pid, executable, prepare_mailbox) == (self.pid, '/fixture/Hades', False)

    def write_memory(self, address, data):
        super().write_memory(address, data)
        if address == self.APP_PTR + APP_TIME_SCALE_OFFSET and data == struct.pack('<f', 3.0):
            raise OSError('fixture lost verification after writing the clock')

    def detach(self):
        self.speed_at_detach = struct.unpack('<f', self.memory[self.APP_PTR + APP_TIME_SCALE_OFFSET])[0]
        super().detach()


def run_speed_only_worker_until_eof(transport, requests, *, vm_interrupted=False):
    requests = [('attach_time_warp', {'pid': transport.pid, 'executable': '/fixture/Hades'}), *requests]
    replies = StringIO()

    def request_lines():
        for index, (method, params) in enumerate(requests):
            if params is None:
                result = json.loads(replies.getvalue().splitlines()[-1])['result']
                params = {'receipt': result['speedReceipt']}
            yield json.dumps({'id': str(index), 'method': method, 'params': params}) + '\n'
        transport.vm_interrupted = vm_interrupted

    lines = request_lines()
    inputs = SimpleNamespace(readline=lambda _limit: next(lines, ''))
    worker = HadesTimeWarpWorker(transport=transport)
    with (
        patch.object(time_warp_worker, 'HadesTimeWarpWorker', return_value=worker),
        patch.object(sys, 'stdin', inputs),
        patch.object(sys, 'stdout', replies),
    ):
        assert time_warp_worker.main() == 0
    return [json.loads(line) for line in replies.getvalue().splitlines()]


def test_speed_only_worker_restores_confirmed_speed_on_eof():
    target = SpeedOnlyMemoryTransport()
    replies = run_speed_only_worker_until_eof(target, [
        ('time_warp.set_speed', {'value': 2.5}),
        ('time_warp.acknowledge_speed', None),
    ])
    assert replies[1]['result']['gameSpeed'] == 2.5
    assert replies[2]['result'] == {'acknowledged': True}
    scale_address = target.APP_PTR + APP_TIME_SCALE_OFFSET
    assert (scale_address, struct.pack('<f', 2.5)) in target.writes
    assert target.speed_at_detach == 1.0
    assert target.detaches == 1


def test_speed_only_worker_skips_eof_reset_without_owning_the_clock():
    target = SpeedOnlyMemoryTransport()
    scale_address = target.APP_PTR + APP_TIME_SCALE_OFFSET
    target.memory[scale_address] = struct.pack('<f', 2.5)
    target.memory[target.addresses[AUTO_RESET_SYMBOL]] = b'\x01'
    replies = run_speed_only_worker_until_eof(target, [('time_warp.current_speed', {})])
    assert replies[1]['result']['gameSpeed'] == 2.5
    assert not target.writes
    assert target.detaches == 1 and target.speed_at_detach == 2.5


def test_speed_only_worker_skips_eof_reset_after_lost_speed_receipt():
    target = SpeedOnlyMemoryTransport()
    replies = run_speed_only_worker_until_eof(target, [
        ('time_warp.set_speed', {'value': 2.5}),
    ])
    assert replies[1]['result']['gameSpeed'] == 2.5
    assert not target.tainted and target.detaches == 1
    assert target.speed_at_detach == 2.5


def test_speed_only_worker_skips_eof_reset_after_unknown_write():
    target = SpeedOnlyMemoryTransport()
    replies = run_speed_only_worker_until_eof(target, [
        ('time_warp.set_speed', {'value': 2.5}),
        ('time_warp.acknowledge_speed', None),
        ('time_warp.set_speed', {'value': 3.0}),
    ])
    assert replies[1]['result']['gameSpeed'] == 2.5
    assert replies[3]['error']['code'] == 'outcome_unknown'
    assert target.tainted and target.detaches == 1
    assert target.speed_at_detach == 3.0


def test_speed_only_worker_skips_eof_reset_after_vm_interruption():
    target = SpeedOnlyMemoryTransport()
    replies = run_speed_only_worker_until_eof(target, [
        ('time_warp.set_speed', {'value': 2.5}),
        ('time_warp.acknowledge_speed', None),
    ], vm_interrupted=True)
    assert replies[2]['result'] == {'acknowledged': True}
    assert target.detaches == 1 and target.speed_at_detach == 2.5


def test_backend_acknowledges_only_a_valid_speed_receipt():
    target = SimpleNamespace(pid=42, executable='/fixture/Hades')
    receipt = {'connected': True, 'pid': target.pid, 'gameSpeed': 2.5, 'speedReceipt': 'verified-operation'}
    for valid in (True, False):
        if not valid:
            receipt = {**receipt, 'pid': target.pid + 1}
        child = Mock(started=True)
        child.request.side_effect = [
            {'result': {'attached': True}},
            {'result': receipt},
            {'result': {'acknowledged': True}},
        ]
        warp = _SidecarTimeWarp(target, lambda: child)
        if valid:
            assert warp.set_speed(2.5) == 2.5
            assert warp.pending_ack('time_warp.set_speed') == {
                'sequence': 1, 'ackId': 'verified-operation', 'method': 'time_warp.set_speed',
            }
            assert child.request.call_args.args[0] == 'time_warp.set_speed'
            warp.acknowledge()
            assert warp.pending_ack('time_warp.set_speed') is None
            assert child.request.call_args.args[:2] == (
                'time_warp.acknowledge_speed', {'receipt': 'verified-operation'}
            )
        else:
            try:
                warp.set_speed(2.5)
            except SidecarTerminalError as error:
                assert error.outcome_unknown
            else:
                raise AssertionError('The Backend accepted a speed receipt from another PID')
            assert [call.args[0] for call in child.request.call_args_list] == [
                'attach_time_warp', 'time_warp.set_speed',
            ]



def test_direct_speed_acknowledgement_follows_durable_confirmation():
    for fail_confirmation in (False, True):
        with TemporaryDirectory(prefix='hades-speed-receipt-') as directory:
            target = SpeedOnlyMemoryTransport()
            worker = HadesTimeWarpWorker(transport=target)
            recovery = HadesRecoveryJournal(Path(directory) / 'recovery.json')
            children_calls = []

            def request(method, params, **_options):
                children_calls.append(method)
                if method == 'time_warp.acknowledge_speed':
                    stored = json.loads(recovery.path.read_text())
                    assert stored['method'] == 'time_warp.set_speed'
                    assert stored['outcome'] == 'confirmed'
                    assert stored['receipt']['ackId'] == params['receipt']
                return {'result': worker.dispatch(method, params)}

            child = Mock(started=True)
            child.request.side_effect = request
            child.close.side_effect = worker.close
            sidecar = DirectHadesSidecar(lambda: child)
            sidecar.started = True
            sidecar._transport.pid = target.pid
            sidecar._transport.executable = '/fixture/Hades'
            runtime = HadesRuntimeClient(sidecar=sidecar, recovery=recovery)
            runtime.connected = True
            runtime.pid = target.pid
            runtime.process_identity = 'fixture-birth'
            with (
                patch.object(sidecar._transport, 'alive', return_value=True),
                patch.object(
                    recovery, 'confirm', wraps=recovery.confirm,
                    side_effect=OSError('fixture could not record the result') if fail_confirmation else None,
                ),
            ):
                if fail_confirmation:
                    try:
                        runtime.set_game_speed(2.5)
                    except AdapterError as error:
                        assert error.code == 'outcome_unknown'
                    else:
                        raise AssertionError('Speed confirmation unexpectedly succeeded')
                    assert target.speed_at_detach == 2.5
                    assert json.loads(recovery.path.read_text())['method'] == 'time_warp.set_speed'
                else:
                    assert runtime.set_game_speed(2.5) == 2.5
                    assert not recovery.path.exists()
                    sidecar.close()
                    assert target.speed_at_detach == 1.0
            assert children_calls[:2] == ['attach_time_warp', 'time_warp.set_speed']
            assert children_calls[2:] == ([] if fail_confirmation else ['time_warp.acknowledge_speed'])

test_speed_only_worker_restores_confirmed_speed_on_eof()
test_speed_only_worker_skips_eof_reset_without_owning_the_clock()
test_speed_only_worker_skips_eof_reset_after_lost_speed_receipt()
test_speed_only_worker_skips_eof_reset_after_unknown_write()
test_speed_only_worker_skips_eof_reset_after_vm_interruption()
test_backend_acknowledges_only_a_valid_speed_receipt()
test_direct_speed_acknowledgement_follows_durable_confirmation()


transport = FakeTransport()
time_warp = FakeTimeWarp()
worker = HadesTimeWarpWorker(transport=transport, time_warp_factory=lambda _: time_warp)
assert worker.dispatch('time_warp.current_speed', {})['gameSpeed'] == 1.0
assert worker.dispatch('time_warp.set_speed', {'value': 2.5})['gameSpeed'] == 2.5
assert worker.dispatch('time_warp.current_speed', {})['gameSpeed'] == 2.5
assert time_warp.events == [('current', None), ('set', 2.5), ('current', None)]

memory_transport = MemoryTransport()
app_warp = HadesSimulationTimeWarp(memory_transport)
real_worker = HadesTimeWarpWorker(transport=memory_transport, time_warp_factory=lambda _: app_warp)
assert app_warp.current_speed() == 1.0
assert memory_transport.writes == []
assert app_warp.reset() == 1.0
assert memory_transport.writes == []
assert real_worker.dispatch('time_warp.set_speed', {'value': 2.5})['gameSpeed'] == 2.5
assert memory_transport.memory[0x100010] == b'\x01'
assert memory_transport.memory[memory_transport.APP_PTR + APP_USE_FIXED_STEP_OFFSET] == b'\x01'
assert app_warp.current_speed() == 2.5
assert real_worker.dispatch('time_warp.set_speed', {'value': 0.0})['gameSpeed'] == 0.0
assert memory_transport.memory[memory_transport.APP_PTR + APP_USE_FIXED_STEP_OFFSET] == b'\x00'
assert real_worker.dispatch('time_warp.set_speed', {'value': 8.0})['gameSpeed'] == 8.0
assert memory_transport.memory[memory_transport.APP_PTR + APP_USE_FIXED_STEP_OFFSET] == b'\x00'
state_disconnected = real_worker.dispatch('disconnect', {})
assert not state_disconnected['connected'] and memory_transport.detaches == 1
assert struct.unpack('<f', memory_transport.memory[memory_transport.APP_PTR + APP_TIME_SCALE_OFFSET])[0] == 1.0
assert memory_transport.memory[0x100010] == b'\x00'
assert memory_transport.memory[memory_transport.APP_PTR + APP_USE_FIXED_STEP_OFFSET] == b'\x01'
for invalid in (True, -0.1, 10.1, float('nan'), float('inf'), '2'):
    try:
        app_warp.set_speed(invalid)
    except AdapterError as error:
        assert error.code == 'invalid_value'
    else:
        raise AssertionError(f'invalid App::TimeScale speed accepted: {invalid!r}')

transport2 = FakeTransport()
time_warp2 = FakeTimeWarp()
time_warp2.speed = 4.0
worker2 = HadesTimeWarpWorker(transport=transport2, time_warp_factory=lambda _: time_warp2)
state = worker2.dispatch('disconnect', {})
assert not state['connected'] and time_warp2.speed == 1.0 and transport2.detaches == 1
assert time_warp2.events == [('reset', None)]

transport3 = FakeTransport()
time_warp3 = FakeTimeWarp()
time_warp3.speed = 3.0
time_warp3.failure = AdapterError('outcome_unknown', 'host.timeWarp.error.outcomeUnknown')
worker3 = HadesTimeWarpWorker(transport=transport3, time_warp_factory=lambda _: time_warp3)
try:
    worker3.dispatch('disconnect', {})
except AdapterError as error:
    assert error.code == 'outcome_unknown'
else:
    raise AssertionError('uncertain speed reset was hidden')
assert transport3.attached and transport3.detaches == 0

# EOF and unexpected end of the JSONL loop must restore the game clock before
# detaching. The close path is distinct from the explicit disconnect command.
transport4 = FakeTransport()
time_warp4 = FakeTimeWarp()
time_warp4.speed = 3.0
worker4 = HadesTimeWarpWorker(transport=transport4, time_warp_factory=lambda _: time_warp4)
worker4.close()
assert transport4.detaches == 1 and time_warp4.speed == 1.0
assert time_warp4.events == [('reset', None)]

# If native reset failed, neither EOF cleanup nor a forced detach may hide
# the unknown outcome or abandon the still attached game process.
transport5 = FakeTransport()
time_warp5 = FakeTimeWarp()
time_warp5.speed = 0.5
time_warp5.failure = AdapterError('outcome_unknown', 'hades.error.outcomeUnknown')
worker5 = HadesTimeWarpWorker(transport=transport5, time_warp_factory=lambda _: time_warp5)
try:
    worker5.close()
except AdapterError as error:
    assert error.code == 'outcome_unknown'
else:
    raise AssertionError('unknown native EOF reset was hidden')
assert transport5.attached and transport5.detaches == 0

known_failure = AdapterError('time_warp_verify_failed', 'host.timeWarp.error.verifyFailed')
assert error_payload(known_failure)['presentation'] == known_failure.presentation
interrupted = AdapterError('outcome_unknown', 'hades.error.luaInterrupted', diagnostic='native interruption')
assert error_payload(interrupted)['presentation'] == 'hades.error.luaInterrupted'
exit_failed = AdapterError('outcome_unknown', 'hades.error.luaTerminationFailed', diagnostic='native kill failed')
assert error_payload(exit_failed)['presentation'] == 'hades.error.luaTerminationFailed'

# An interrupted VM must not enter another native reset on disconnect or EOF.
for operation in ('disconnect', 'close'):
    interrupted_transport = FakeTransport()
    interrupted_transport.vm_interrupted = True
    interrupted_time_warp = FakeTimeWarp()
    interrupted_worker = HadesTimeWarpWorker(transport=interrupted_transport,
                                           time_warp_factory=lambda _: interrupted_time_warp)
    if operation == 'disconnect':
        interrupted_worker.dispatch('disconnect', {})
    else:
        interrupted_worker.close()
    assert interrupted_time_warp.events == [] and interrupted_transport.detaches == 1

# An already-tainted transport keeps explicit disconnect blocked with restart_required,
# yet EOF close still releases the debugger instead of crashing before transport.close().
tainted_transport = MemoryTransport()
tainted_worker = HadesTimeWarpWorker(
    transport=tainted_transport,
    time_warp_factory=HadesSimulationTimeWarp,
)
assert tainted_worker.dispatch('time_warp.set_speed', {'value': 0.0})['gameSpeed'] == 0.0
tainted_transport.tainted = True
try:
    tainted_worker.dispatch('disconnect', {})
except AdapterError as error:
    assert error.code == 'restart_required'
else:
    raise AssertionError('tainted disconnect was accepted')
assert tainted_transport.attached and tainted_transport.detaches == 0
tainted_worker.close()
assert not tainted_transport.attached and tainted_transport.detaches == 1
assert struct.unpack('<f', tainted_transport.memory[
    tainted_transport.APP_PTR + APP_TIME_SCALE_OFFSET
])[0] == 1.0, 'tainted EOF detached while 0x clock lease survived'
assert tainted_transport.memory[0x100010] == b'\x00'
assert tainted_transport.memory[tainted_transport.APP_PTR + APP_USE_FIXED_STEP_OFFSET] == b'\x01'

# A failed last-chance cleanup must preserve the debugger attachment; after
# the transport is writable again, EOF cleanup may be retried without replay.
failed_cleanup_transport = MemoryTransport()
failed_cleanup_worker = HadesTimeWarpWorker(
    transport=failed_cleanup_transport,
    time_warp_factory=HadesSimulationTimeWarp,
)
assert failed_cleanup_worker.dispatch('time_warp.set_speed', {'value': 0.0})['gameSpeed'] == 0.0
failed_cleanup_transport.tainted = True
original_write = failed_cleanup_transport.write_memory
def fail_cleanup_write(address, data):
    raise AdapterError('memory_error', 'hades.error.debuggerCall', diagnostic='write denied')
failed_cleanup_transport.write_memory = fail_cleanup_write
try:
    failed_cleanup_worker.close()
except AdapterError as error:
    assert error.code == 'outcome_unknown'
else:
    raise AssertionError('failed tainted EOF cleanup detached')
assert failed_cleanup_transport.attached and failed_cleanup_transport.detaches == 0
failed_cleanup_transport.write_memory = original_write
failed_cleanup_worker.close()
assert not failed_cleanup_transport.attached and failed_cleanup_transport.detaches == 1
assert struct.unpack('<f', failed_cleanup_transport.memory[
    failed_cleanup_transport.APP_PTR + APP_TIME_SCALE_OFFSET
])[0] == 1.0

print('hades_game_native_simulation_time_warp_worker_contract_ok')
