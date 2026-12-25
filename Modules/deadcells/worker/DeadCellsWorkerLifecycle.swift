#if canImport(Darwin)
import Foundation

/// Bridges Dead Cells' 1-byte mailbox wake event (`MGT_MAILBOX_WAKE_RUNTIME_READY`)
/// to Core's standard Worker lifecycle protocol without polling the game.
final class DeadCellsMailboxLifecycle: WorkerLifecycleObserver {
    typealias Emitter = (UUID, UInt64, BackendLifecycleSignal) -> Void

    private let queue = DispatchQueue(label: "MacGamingTrainer.DeadCellsLifecycle")
    private let route: any DeadCellsLiveRoute
    private let emit: Emitter
    private var subscription: BackendLifecycleRequest?
    private var sequence: UInt64 = 0

    init(route: any DeadCellsLiveRoute, emit: @escaping Emitter) {
        self.route = route
        self.emit = emit
        route.setRuntimeReadyHandler { [weak self] in
            self?.notifyRuntimeReady()
        }
    }

    func observe(_ request: BackendLifecycleRequest) -> Bool {
        queue.sync {
            if subscription == request { return true }
            subscription = request
            sequence = 0
            publish(.observationAvailable)
            return true
        }
    }

    func stop() {
        route.setRuntimeReadyHandler(nil)
        queue.sync {
            subscription = nil
        }
    }

    private func notifyRuntimeReady() {
        queue.async { [weak self] in
            self?.publish(.runtimeReady)
        }
    }

    private func publish(_ signal: BackendLifecycleSignal) {
        guard let subscription,
              subscription.running || signal == .observationAvailable || signal == .observationUnavailable else { return }
        sequence &+= 1
        emit(subscription.subscription, sequence, signal)
    }
}

extension DeadCellsWorker {
    func makeLifecycleObserver(
        emit: @escaping (UUID, UInt64, BackendLifecycleSignal) -> Void
    ) -> (any WorkerLifecycleObserver)? {
        guard let live else { return nil }
        return DeadCellsMailboxLifecycle(route: live, emit: emit)
    }
}
#endif
