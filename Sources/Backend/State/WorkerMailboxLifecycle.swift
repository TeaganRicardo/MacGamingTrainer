import Foundation

/// The native byte is only a hint from an installed mailbox lease. Keep its
/// process and subscription authority together; never enqueue an unscoped
/// event which could acquire a replacement subscription when delivered.
final class WorkerMailboxLifecycle: WorkerLifecycleObserver, @unchecked Sendable {
    typealias Emitter = (UUID, UInt64, BackendLifecycleSignal) -> Void

    struct Lease: Equatable, Sendable {
        fileprivate let generation = UUID()
        let pid: Int32
    }

    private struct Source {
        let lease: Lease
        let current: () -> Bool
        var subscription: UUID?
        // A newly acquired route can precede the Host's process observation.
        // Only an exact later PID may settle this previously unscoped hint.
        var installed = false
        var awaitingIdentity: Bool
        var pending: BackendLifecycleSignal?
    }

    private struct Hint: Sendable {
        let lease: Lease
        let subscription: UUID
        let signal: BackendLifecycleSignal
    }

    private let lock = NSLock()
    private let delivery: DispatchQueue
    private var emit: Emitter?
    private var subscription: BackendLifecycleRequest?
    private var sequence: UInt64 = 0
    private var source: Source?
    private var revision = UUID()

    // Socket hints invalidate cached observations even without a Host subscription.
    func observationRevision() -> UUID {
        lock.lock(); defer { lock.unlock() }
        return revision
    }

    init(delivery: DispatchQueue = DispatchQueue(label: "MacGamingTrainer.WorkerMailboxLifecycle")) {
        self.delivery = delivery
    }

    func setEmitter(_ emitter: @escaping Emitter) {
        lock.lock(); defer { lock.unlock() }
        emit = emitter
    }

    func observe(_ request: BackendLifecycleRequest) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if subscription == request { return true }
        let previouslyRunning = subscription?.running == true
        subscription = request
        sequence = 0
        var pending: Hint?
        if var active = source {
            if request.running, request.pid == active.lease.pid {
                // This is an exact process discovery, not replay of a hint
                // delivered under a previous subscription. A live lease may
                // subsequently send fresh hints under this matching request.
                if active.awaitingIdentity, active.installed, let signal = active.pending {
                    pending = Hint(lease: active.lease, subscription: request.subscription, signal: signal)
                }
                // Preserve an early unscoped hint during installation, but
                // never transfer a previous exact subscription's hint.
                if active.installed || !active.awaitingIdentity { active.pending = nil }
                active.subscription = request.subscription
                active.awaitingIdentity = false
            } else {
                // An unidentified replacement may not inherit a previous
                // subscription's events. A newly acquired, still-unidentified
                // lease may keep one hint until its exact PID is observed.
                if active.subscription != nil || (!request.running && previouslyRunning) {
                    active.awaitingIdentity = false
                    active.pending = nil
                }
                active.subscription = nil
            }
            source = active
        }
        publish(.observationAvailable)
        if let pending { enqueue(pending) }
        return true
    }

    /// Exactly one token per installed socket generation, also when the game
    /// itself is unchanged. A failed install retires its candidate token.
    func installLease<Result>(pid: Int32, current: @escaping () -> Bool,
                              _ install: (Lease) throws -> Result) rethrows -> Result {
        let lease = prepareLease(pid: pid, current: current)
        do {
            let result = try install(lease)
            lock.lock(); defer { lock.unlock() }
            if var active = source, active.lease == lease {
                active.installed = true
                if let id = active.subscription, let signal = active.pending {
                    active.pending = nil
                    enqueue(Hint(lease: lease, subscription: id, signal: signal))
                }
                source = active
            }
            return result
        } catch {
            retireLease(lease)
            throw error
        }
    }

    private func prepareLease(pid: Int32, current: @escaping () -> Bool) -> Lease {
        lock.lock(); defer { lock.unlock() }
        revision = UUID()
        let lease = Lease(pid: pid)
        let request = subscription
        // A running nil-PID record is not a process identity. Its token can
        // already be obsolete on the Host by the time this socket wakes;
        // hold an unscoped hint for this lease until a matching PID arrives.
        let matches = request?.running == true && request?.pid == pid
        source = Source(lease: lease, current: current,
                        subscription: matches ? request?.subscription : nil,
                        awaitingIdentity: !matches)
        return lease
    }

    func retireLease(_ lease: Lease) {
        lock.lock(); defer { lock.unlock() }
        if source?.lease == lease { source = nil; revision = UUID() }
    }

    /// Retire the currently installed lease without replacing the Host subscription.
    func retire() {
        lock.lock(); defer { lock.unlock() }
        source = nil
        revision = UUID()
    }

    /// Capture the subscription synchronously on the socket callback. The
    /// subsequent process check and pipe write must not block the command
    /// semaphore's wake queue or adopt a later subscription token.
    func receive(_ signal: BackendLifecycleSignal, from lease: Lease) {
        lock.lock(); defer { lock.unlock() }
        guard var active = source, active.lease == lease else { return }
        revision = UUID()
        if let request = subscription, request.running, active.subscription == request.subscription,
           request.pid == lease.pid {
            if active.installed {
                enqueue(Hint(lease: lease, subscription: request.subscription, signal: signal))
            } else {
                active.pending = signal
                source = active
            }
        } else if active.awaitingIdentity {
            active.pending = signal
            source = active
        }
    }

    private func enqueue(_ hint: Hint) {
        delivery.async { [weak self] in self?.deliver(hint) }
    }

    private func owns(_ hint: Hint) -> Bool {
        source?.installed == true && source?.lease == hint.lease && source?.subscription == hint.subscription &&
            subscription?.subscription == hint.subscription && subscription?.running == true &&
            subscription?.pid == hint.lease.pid
    }

    private func deliver(_ hint: Hint) {
        // The endpoint's process/executable proof is needed only for a hint,
        // not on a timer. Recheck both generations after that external read.
        lock.lock()
        let current = owns(hint) ? source?.current : nil
        lock.unlock()
        guard current?() == true else { return }
        lock.lock(); defer { lock.unlock() }
        guard owns(hint) else { return }
        publish(hint.signal)
    }

    func stop() {
        lock.lock(); defer { lock.unlock() }
        source = nil
        revision = UUID()
        subscription = nil
        emit = nil
    }

    private func publish(_ signal: BackendLifecycleSignal) {
        guard let subscription, let emit else { return }
        sequence &+= 1
        emit(subscription.subscription, sequence, signal)
    }
}
