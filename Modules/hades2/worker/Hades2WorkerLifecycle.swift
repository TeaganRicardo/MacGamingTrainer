#if canImport(Darwin)
import Foundation

extension Hades2Worker {
    func makeLifecycleObserver(emit: @escaping (UUID, UInt64, BackendLifecycleSignal) -> Void) -> (any WorkerLifecycleObserver)? {
        WorkerLogLifecycle<Hades2RunLogEvent>(emit: emit, signal: { event in
            switch event {
            case .mainMenu: return .mainMenu
            case .runtimeReset: return .runtimeReset
            case .runtimeReady: return .runtimeReady
            }
        }, make: { deliver, onEvent in
            let log = Hades2RunLogWatcher(deliver: deliver, onEvent: onEvent)
            return .init(available: { log.canObserveLifecycle }, update: { request, _ in
                let ready = log.targetLifetimeChanged(running: request.running, seedPID: request.running ? request.pid : nil)
                return ready ? [.runtimeReady] : []
            }, stop: log.stop)
        })
    }
}
#endif
