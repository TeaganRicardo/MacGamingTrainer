#if canImport(Darwin)
import Foundation

enum Hades2RunLogEvent: Equatable, Sendable {
    case mainMenu
    case runtimeReset
    case runtimeReady
}

/// Hades-specific lifecycle signal. It watches the game's own log writes
/// instead of polling the process or connecting on a timer.
final class Hades2RunLogWatcher {
    private final class Parser {
        private var runtimeResetPending = false
        private var shuttingDown = false
        private(set) var ready = false

        func reset() {
            runtimeResetPending = false
            shuttingDown = false
            ready = false
        }

        func parse(_ line: String) -> Hades2RunLogEvent? {
            if line.contains("Shutting down") {
                shuttingDown = true
                runtimeResetPending = false
                ready = false
                return nil
            }
            guard !shuttingDown else { return nil }
            if line.contains("Loading package: MainMenu.pkg") {
                ready = false
                return .mainMenu
            }
            if line.contains("App.Reset Start") || line.contains("Lua interface destroyed") {
                if !runtimeResetPending {
                    runtimeResetPending = true
                    ready = false
                    return .runtimeReset
                }
                return nil
            }
            if runtimeResetPending && line.contains("Finished loadScreen onExit") {
                runtimeResetPending = false
                ready = true
                return .runtimeReady
            }
            return nil
        }
    }

    private let watcher: BackendLogTail<Hades2RunLogEvent>
    private let parser: Parser

    init(
        directoryURL: URL? = nil,
        deliver: @escaping (@escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) },
        onEvent: @escaping (Hades2RunLogEvent) -> Void
    ) {
        let support = directoryURL ?? URL(fileURLWithPath: ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Library/Application Support/Supergiant Games/Hades II", isDirectory: true)
        let parser = Parser()
        self.parser = parser
        self.watcher = BackendLogTail(
            queueLabel: "MacGamingTrainer.Hades2RunLogWatcher",
            directoryURL: support,
            logFileName: "Hades II.log",
            catchUpOnTargetStart: false,
            deliver: deliver,
            resetParser: { parser.reset() },
            parseLine: { parser.parse($0) },
            onEvent: onEvent
        )
    }

    var canObserveLifecycle: Bool {
        watcher.canObserveLifecycle
    }

    func start() {
        watcher.start()
    }

    func stop() {
        watcher.stop()
    }

    /// Host process replacement retires queued delivery before a new cursor is
    /// installed. Backend restarts use start(), preserving this game lifetime.
    @discardableResult
    func targetLifetimeChanged(running: Bool, seedPID: Int32? = nil) -> Bool {
        let recovered = watcher.targetLifetimeChanged(running: running, seedCurrentPID: seedPID,
            seedFinalEvents: { [parser] in parser.ready ? [.runtimeReady] : [] })
        // Only the final state can seed readiness. The parser itself retains
        // an unfinished reset across the historical/live cursor boundary.
        return recovered.last == .runtimeReady
    }
}

#endif
