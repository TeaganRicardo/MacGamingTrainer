#if canImport(Darwin)
import Foundation

extension HadesWorker {
    func makeLifecycleObserver(emit: @escaping (UUID, UInt64, BackendLifecycleSignal) -> Void) -> (any WorkerLifecycleObserver)? {
        WorkerLogLifecycle<HadesRunLogEvent>(emit: emit, signal: { event in
            switch event {
            case .bootReady: return .bootReady
            case .mainMenu: return .mainMenu
            case .runtimeReset: return .runtimeReset
            case .roomTransitionStarted: return .roomTransitionStarted
            case .roomLoaded: return .roomLoaded
            }
        }, make: { deliver, onEvent in
            let log = HadesRunLogWatcher(deliver: deliver, onEvent: onEvent)
            return .init(available: { log.canObserveLifecycle }, update: { request, newPID in
                var events: [BackendLifecycleSignal] = []
                if let initial = log.targetLifetimeChanged(running: request.running) {
                    events.append(initial == .mainMenu ? .initialMenu : .initialLoading)
                }
                if newPID && request.running && log.currentLifetimeReady(pid: request.pid) { events.append(.bootReady) }
                return events
            }, stop: log.stop)
        })
    }
}
#endif
