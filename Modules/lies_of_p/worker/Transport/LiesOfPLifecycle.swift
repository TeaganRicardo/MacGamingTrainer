import Foundation

/// The lease socket carries hints, never readings. A callback queued by a
/// retired socket cannot wake a new session, even in the same process.
final class LiesOfPLifecycle: WorkerLifecycleObserver, @unchecked Sendable {
    typealias Emitter = (UUID, UInt64, BackendLifecycleSignal) -> Void
    private let queue = DispatchQueue(label: "MacGamingTrainer.LiesOfP.lifecycle")
    private var emit: Emitter?
    private var request: BackendLifecycleRequest?
    private var sequence: UInt64 = 0
    private var generation = UUID()
    private var sceneRevision = UUID()

    // Lease hints invalidate receipt-backed readings even when no Host
    // subscription is currently registered. They never become readings.
    func observationRevision() -> UUID { queue.sync { sceneRevision } }

    func configure(_ emitter: @escaping Emitter) { queue.sync { emit = emitter } }

    func observe(_ request: BackendLifecycleRequest) -> Bool {
        queue.sync {
            if self.request != request {
                self.request = request
                sequence = 0
                publish(.observationAvailable)
            }
        }
        return true
    }

    func stop() {
        queue.sync { request = nil; emit = nil; generation = UUID(); sceneRevision = UUID() }
    }

    func retire() { queue.sync { generation = UUID(); sceneRevision = UUID() } }

    func listener(for pid: Int32) -> @Sendable (UInt8) -> Void {
        let owner = UUID()
        queue.sync { generation = owner; sceneRevision = UUID() }
        return { [weak self] event in
            guard event == 2 || event == 3 else { return }
            self?.queue.async { [weak self] in
                guard let self, generation == owner else { return }
                sceneRevision = UUID()
                guard request?.running == true, request?.pid == nil || request?.pid == pid else { return }
                publish(event == 2 ? .runtimeReady : .mainMenu)
            }
        }
    }

    private func publish(_ signal: BackendLifecycleSignal) {
        guard let request, let emit else { return }
        sequence &+= 1
        emit(request.subscription, sequence, signal)
    }
}
