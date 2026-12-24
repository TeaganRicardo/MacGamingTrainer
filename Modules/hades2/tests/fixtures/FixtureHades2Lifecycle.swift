import Foundation
import TrainerCore

/// Synthetic model-only bridge; no shipping frontend contains log parsing.
@MainActor
final class FixtureHades2Lifecycle: TrainerLifecycleSource {
    var onEvent: ((BackendLifecycleSignal) -> Void)?
    var onAvailability: ((Bool?) -> Void)?
    var canObserveLifecycle: Bool? { watcher.canObserveLifecycle }
    private var watcher: Hades2RunLogWatcher!

    init(directory: URL) {
        watcher = Hades2RunLogWatcher(directoryURL: directory) { [weak self] event in
            let signal: BackendLifecycleSignal
            switch event {
            case .mainMenu: signal = .mainMenu
            case .runtimeReset: signal = .runtimeReset
            case .runtimeReady: signal = .runtimeReady
            }
            self?.onEvent?(signal)
        }
    }
    func targetLifetimeChanged(running: Bool, pid: Int32?) {
        watcher.targetLifetimeChanged(running: running)
        onAvailability?(canObserveLifecycle)
    }
    func start() { watcher.start() }
    func stop() { watcher.stop() }
}
