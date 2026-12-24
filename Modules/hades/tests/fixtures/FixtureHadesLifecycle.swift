import Foundation
import TrainerCore

/// Synthetic-model fixture only. The same Worker parser/tailer is compiled
/// into this test harness over a private directory; production frontends do
/// not import these sources or read game logs. Worker wire behavior is tested
/// separately through the real selected Worker.
@MainActor
final class FixtureHadesLifecycle: TrainerLifecycleSource {
    var onEvent: ((BackendLifecycleSignal) -> Void)?
    private(set) var signals: [BackendLifecycleSignal] = []
    var onAvailability: ((Bool?) -> Void)?
    var canObserveLifecycle: Bool? { watcher.canObserveLifecycle }
    private var watcher: HadesRunLogWatcher!

    init(directory: URL) {
        watcher = HadesRunLogWatcher(directoryURL: directory) { [weak self] event in
            let signal: BackendLifecycleSignal
            switch event {
            case .bootReady: signal = .bootReady
            case .mainMenu: signal = .mainMenu
            case .runtimeReset: signal = .runtimeReset
            case .roomTransitionStarted: signal = .roomTransitionStarted
            case .roomLoaded: signal = .roomLoaded
            }
            self?.signals.append(signal)
            self?.onEvent?(signal)
        }
    }
    func targetLifetimeChanged(running: Bool, pid: Int32?) {
        if let initial = watcher.targetLifetimeChanged(running: running) {
            onEvent?(initial == .mainMenu ? .initialMenu : .initialLoading)
        }
        onAvailability?(canObserveLifecycle)
    }
    func start() { watcher.start() }
    func stop() { watcher.stop() }
}
