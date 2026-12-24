import Foundation
#if canImport(Darwin)
import Darwin
#endif

#if canImport(Darwin)
/// Serializes target updates with delivery, so a queued event from a retired
/// file source can never acquire the next subscription's token.
final class WorkerLogLifecycle<Event: Sendable>: WorkerLifecycleObserver {
    typealias Emitter = (UUID, UInt64, BackendLifecycleSignal) -> Void
    typealias MakeWatcher = (@escaping (@escaping () -> Void) -> Void, @escaping (Event) -> Void) -> Watcher
    struct Watcher {
        let available: () -> Bool
        let update: (BackendLifecycleRequest, Bool) -> [BackendLifecycleSignal]
        let stop: () -> Void
    }
    private let queue = DispatchQueue(label: "MacGamingTrainer.WorkerLifecycle")
    private let emit: Emitter
    private let signal: (Event) -> BackendLifecycleSignal
    private var subscription: BackendLifecycleRequest?
    private var sequence: UInt64 = 0
    private var watcher: Watcher!

    init(emit: @escaping Emitter, signal: @escaping (Event) -> BackendLifecycleSignal,
         make: MakeWatcher) {
        self.emit = emit
        self.signal = signal
        watcher = make({ [queue] action in queue.async(execute: DispatchWorkItem(block: action)) },
                       { [weak self] event in
                           guard let self else { return }
                           self.publish(self.signal(event))
                       })
    }

    func observe(_ request: BackendLifecycleRequest) -> Bool {
        queue.sync {
            if subscription == request { return watcher.available() }
            let first = subscription == nil || subscription?.pid != request.pid
            subscription = request
            sequence = 0
            let initial = watcher.update(request, first)
            let available = watcher.available()
            publish(available ? .observationAvailable : .observationUnavailable)
            for signal in initial { publish(signal) }
            return available
        }
    }

    private func publish(_ signal: BackendLifecycleSignal) {
        guard let subscription, subscription.running || signal == .observationAvailable || signal == .observationUnavailable else { return }
        sequence &+= 1
        emit(subscription.subscription, sequence, signal)
    }

    func stop() {
        queue.sync { subscription = nil; watcher.stop() }
    }
}

/// A tiny target-generation sideband uses the same private session directory
/// as the JSONL transport. Directory notifications remain independent of a
/// long synchronous game command; no polling or second command reader.
final class WorkerLifecycleMonitor {
    private let queue = DispatchQueue(label: "MacGamingTrainer.WorkerLifecycleTarget")
    private let channel: BackendFileChannel
    private let observer: any WorkerLifecycleObserver
    private var source: DispatchSourceFileSystemObject?
    private var previous: BackendLifecycleRequest?

    init(channel: BackendFileChannel, observer: any WorkerLifecycleObserver) {
        self.channel = channel; self.observer = observer
    }

    func start() {
        queue.sync {
            guard source == nil else { return }
            let fd = open(channel.directory.path, O_EVTONLY | O_CLOEXEC | O_NOFOLLOW)
            guard fd >= 0 else { return }
            let next = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
                eventMask: [.write, .rename, .delete], queue: queue)
            next.setEventHandler { [weak self] in self?.readLatest() }
            next.setCancelHandler { close(fd) }
            source = next
            next.resume()
            readLatest()
        }
    }

    private func readLatest() {
        guard source != nil, let observation = try? channel.readLifecycleObservation(), observation != previous else { return }
        previous = observation
        _ = observer.observe(observation)
    }

    func stop() {
        queue.sync {
            source?.cancel()
            source = nil
            previous = nil
        }
    }
}
#endif
