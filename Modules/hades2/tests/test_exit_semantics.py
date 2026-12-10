import sys
import tempfile
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'Backend'))
sys.path.insert(0, str(ROOT / 'tests'))

from core.adapter import AdapterError
from games.hades2.adapter import Hades2Adapter
from games.hades2.persistence import PersistenceError
from hades2_resident_session_fakes import FakeResidentSession
from hades2_adapter_fixture import FakeTimeWarpController, hades2_adapter_context
from swift_test_compiler import SWIFT_CORE_MODULE, SwiftModule, compile_swift_test, portable_runtime_core_module

model = (ROOT/'Modules/hades2/frontend/Hades2Model.swift').read_text()

start = model.index('    private func detachForTermination')
termination = model[start:model.index('\n}\n\nprivate extension Hades2FeatureKey', start)]
swift = r'''
import Foundation
final class Session {
    var isRunning = true
    var stopped = false
    func stop(suppressTerminationError: Bool) { stopped = true }
}
struct Services {
    var targetObservation = 1
}
enum ExitRequest: Equatable {
    case resetDesired, disableAllOnQuit(attachedPID: Int), disconnect
}
final class ExitHarness {
    var connected = true, exiting = false
    var services = Services()
    var terminationTargetObservation: Int?
    var backendSession = Session()
    var pid: Int? = 4242
    var commands: [ExitRequest] = []
    var onReset: (() -> Void)?
    var activeFeatures: [String: Bool] = [:], dormantFeatures: [String: Bool] = [:]
    var gatheringProbabilities: [String: Double] = [:]
    var chaosGateProbability: Double?
    var gameSpeed = 1.0
    var nextRoomReward: String?
    var healthLocked = false, manaLocked = false, armorLocked = false
    var failReset = false, failCleanup = false
    func invalidateTextEdits() {}
    func sendBarrier(_ command: ExitRequest, title: String, announceSuccess: Bool,
                     completion: @escaping (Bool) -> Void) {
        commands.append(command)
        if command == .resetDesired { onReset?() }
        completion(command == .resetDesired ? !failReset : !failCleanup)
    }
''' + termination + r'''
}
@main struct Main {
    static func main() {
        for family in ["gathering", "chaos", "nextRoom", "speed", "lock", "default"] {
            for failure in ["none", "reset", "cleanup"] {
                let model = ExitHarness()
                switch family {
                case "gathering": model.gatheringProbabilities = ["fishing": 100]
                case "chaos": model.chaosGateProbability = 100
                case "nextRoom": model.nextRoomReward = "Money"
                case "speed": model.gameSpeed = 2
                case "lock": model.healthLocked = true
                default: break
                }
                model.failReset = failure == "reset"
                model.failCleanup = failure == "cleanup"
                var finished = false
                model.prepareForTermination { finished = true }
                precondition(model.commands == [.resetDesired, .disableAllOnQuit(attachedPID: 4242), .disconnect],
                    "\(family)/\(failure): verified connection skipped resident teardown: \(model.commands)")
                precondition(finished && !model.backendSession.stopped,
                    "module cleanup must return session ownership to the Context")
            }
        }
        let disconnected = ExitHarness()
        disconnected.connected = false
        disconnected.prepareForTermination { }
        precondition(disconnected.commands == [.resetDesired])
        let replaced = ExitHarness()
        replaced.terminationTargetObservation = 0
        replaced.prepareForTermination { }
        precondition(replaced.commands == [.resetDesired, .disconnect])
        let changedWhileResetting = ExitHarness()
        changedWhileResetting.onReset = { [weak changedWhileResetting] in changedWhileResetting?.pid = 5252 }
        changedWhileResetting.prepareForTermination { }
        precondition(changedWhileResetting.commands == [.resetDesired, .disconnect])
        let stopped = ExitHarness()
        stopped.backendSession.isRunning = false
        var stoppedFinished = false
        stopped.prepareForTermination { stoppedFinished = true }
        precondition(stoppedFinished && stopped.commands.isEmpty && !stopped.backendSession.stopped)
    }
}
'''
with tempfile.TemporaryDirectory(prefix='mgt-exit-swift-') as temporary:
    source = Path(temporary) / 'Exit.swift'
    executable = Path(temporary) / 'exit'
    source.write_text(swift)
    # Portable: the Linux lane has no SwiftUI/AppKit, so this compiles only these
    # Foundation-level files; the harness carries the extracted termination text.
    compile_swift_test(
        modules=[portable_runtime_core_module(ROOT),
                 SwiftModule('Hades2', [ROOT/'Modules/hades2/frontend/Hades2Types.swift',
                                        ROOT/'Modules/hades2/frontend/Generated/Hades2Feature.generated.swift',
                                        ROOT/'Modules/hades2/frontend/Generated/Hades2Command.generated.swift'],
                             (SWIFT_CORE_MODULE,))],
        harness_sources=[source], output=executable, cwd=ROOT,
    )
    result = subprocess.run([str(executable)], text=True, capture_output=True)
    assert result.returncode == 0, result.stdout + result.stderr

# reset_desired command identity/routing is covered at the Hades Host
# command-contract seam. This test owns only exit/reset behavior.


def make_adapter(prefix, session=None):
    base = Path(tempfile.mkdtemp(prefix=prefix))
    context = hades2_adapter_context(base)
    session = session or FakeResidentSession()
    adapter = Hades2Adapter(
        context=context,
        resident_session=session,
        time_warp_controller=FakeTimeWarpController(),
    )
    return base, session, adapter


# reset_desired is persistence-only. It must not attach, observe, mutate or
# reconcile the resident session, even when Host state still says connected.
_, reset_session, reset_adapter = make_adapter('mgt-exit-reset-')
reset_session.live = False
reset_adapter.state.update(connected=True, status='ready', scene='run')
reset_adapter.preferences['invincibility'] = True
before_invalidations = reset_session.invalidations
reset_result = reset_adapter.reset_desired()
assert reset_session.calls == []
assert reset_session.invalidations == before_invalidations
assert reset_result['connected'] is False
assert reset_adapter.preferences['invincibility'] is False


# If the durable reset write fails, runtime teardown is still best-effort. The
# failure must happen before reattach/mutation, and it is surfaced only after
# the teardown boundary returns.
events = []


class ExitSession(FakeResidentSession):
    def __init__(self):
        super().__init__({
            'status': 'ready',
            'scene': 'run',
            'capabilities': {},
            'desiredFeatures': {},
            'activeFeatures': {},
            'dormantFeatures': {},
            'featureErrors': {},
            'resources': [],
            'elements': [],
            'stats': {},
            'boonRarity': {},
            'gatheringProbabilities': {},
            'chaosGateProbability': None,
        }, pid=None)
        self.live = False

    def attach(self, pid):
        events.append('attach')
        super().attach(pid)

    def detach(self):
        events.append(('detach', self.pid))
        super().detach()

    def mutate(self, command, params=None):
        assert 'attachedPid' not in params
        events.append(('mutate', command))
        return super().mutate(command, params)


_, exit_session, exit_adapter = make_adapter('mgt-exit-disable-', ExitSession())
exit_adapter.state.update(connected=False, pid=None, status='disconnected', scene='unknown')
exit_adapter.preferences['invincibility'] = True
original_preferences = dict(exit_adapter.preferences)


def failing_save(preferences):
    events.append('persist-reset')
    raise PersistenceError('simulated durable reset failure')


exit_adapter.preference_store.save = failing_save


def fake_scan():
    events.append('scan')
    exit_adapter.state['pid'] = 4242
    exit_adapter.state['status'] = 'disconnected'
    return dict(exit_adapter.state)


exit_adapter.scan = fake_scan
try:
    exit_adapter.execute('disable_all', {})
except PersistenceError as error:
    assert 'simulated durable reset failure' in str(error)
else:
    raise AssertionError('durable teardown failure was hidden')

assert events[0] == 'persist-reset'
assert events.index('persist-reset') < events.index('attach')
assert events.index('attach') < events.index(('mutate', 'disable_all'))
assert exit_adapter.preferences == original_preferences, (
    'failed durable reset must not pretend in-memory desired state was cleared'
)

# The Host still sees the acknowledged reset reply for the old PID when
# the attachment is lost before the cleanup command reaches the adapter.
for case in ('trusted', 'replacement', 'wrong_owner', 'lost', 'unknown'):
    _, resident, adapter = make_adapter('mgt-quit-owner-', ExitSession())
    resident.attach(4242)
    adapter.state.update(connected=True, pid=4242, status='ready')
    adapter.recovery.identity_provider = lambda pid: 'fixture-start-' + str(pid)
    adapter.recovery.bind(4242)
    adapter.preferences['invincibility'] = True
    reset = adapter.dispatch('reset_desired', {}, 'quit-reset')
    assert reset['connected'] and not adapter.preferences['invincibility']
    events.clear()

    def discover():
        events.append('scan')
        adapter.state['pid'] = 5252 if case == 'replacement' else None
        return dict(adapter.state)

    adapter.scan = discover
    if case == 'unknown':
        adapter.recovery.begin(4242, 'set_vital')
    elif case == 'wrong_owner':
        resident.attach(5252)
        adapter.recovery.bind(5252)
        events.clear()
    elif case != 'trusted':
        resident.live = False

    try:
        adapter.dispatch('disable_all', {'attachedPid': 4242}, 'quit-cleanup')
    except AdapterError as error:
        assert error.code == ('outcome_unknown' if case == 'unknown' else 'disconnected'), (case, error.code)
    else:
        assert case == 'trusted', case
    adapter.dispatch('disconnect', {}, 'quit-detach')
    expected = [('detach', 5252 if case == 'wrong_owner' else 4242)]
    assert adapter.time_warp.calls == ([('reset', 1.0)] if case == 'trusted' else []), case
    if case == 'trusted':
        expected.insert(0, ('mutate', 'disable_all'))
    assert events == expected and resident.pid is None, (case, events)

print('exit_semantics_ok')
