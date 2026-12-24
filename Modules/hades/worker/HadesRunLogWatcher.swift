#if canImport(Darwin)
import Foundation

enum HadesRunLogEvent: Equatable, Sendable {
    case bootReady
    case mainMenu
    case runtimeReset
    case roomTransitionStarted
    case roomLoaded
}

/// Hades I lifecycle watcher over `Hades.log` (never polls the game process).
final class HadesRunLogWatcher {
    private final class Parser {
        private var bootReadyEmitted = false
        private var runtimeResetPending = false
        private var shuttingDown = false

        func reset() {
            bootReadyEmitted = false
            runtimeResetPending = false
            shuttingDown = false
        }

        func parse(_ rawLine: String) -> HadesRunLogEvent? {
            let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
            if line.contains("App.cpp:") && line.contains("Shutting down") {
                shuttingDown = true
                runtimeResetPending = false
                return nil
            }
            guard !shuttingDown else { return nil }

            if line.contains("App.Reset Start") || line.contains("Lua interface destroyed") {
                if !runtimeResetPending {
                    runtimeResetPending = true
                    return .runtimeReset
                }
                return nil
            }
            if line.contains("Launch took ") || line.contains("Done with boot load") {
                runtimeResetPending = false
                if !bootReadyEmitted {
                    bootReadyEmitted = true
                    return .bootReady
                }
                return nil
            }
            if line.contains("MainMenuScreen.sjson") {
                runtimeResetPending = false
                return .mainMenu
            }
            if line.contains("World::Begin()") {
                return .roomTransitionStarted
            }
            // A load can begin before the Trainer opens. Pair the completion
            // with the outstanding scene in the model, not just future lines.
            if line.contains("end of postLoadTask") || line.contains("Finished PostLaod") {
                runtimeResetPending = false
                return .roomLoaded
            }
            return nil
        }
    }

    private let watcher: BackendLogTail<HadesRunLogEvent>
    private var initialLogURL: URL?
    private let logURL: URL

    init(
        directoryURL: URL? = nil,
        deliver: @escaping (@escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) },
        onEvent: @escaping (HadesRunLogEvent) -> Void
    ) {
        let support = directoryURL ?? URL(fileURLWithPath: ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Library/Application Support/Supergiant Games/Hades", isDirectory: true)
        logURL = support.appendingPathComponent("Hades.log")
        initialLogURL = logURL
        let parser = Parser()
        self.watcher = BackendLogTail(
            queueLabel: "MacGamingTrainer.HadesRunLogWatcher",
            directoryURL: support,
            logFileName: "Hades.log",
            catchUpOnTargetStart: true,
            deliver: deliver,
            resetParser: { parser.reset() },
            parseLine: { parser.parse($0) },
            onEvent: onEvent
        )
    }

    /// After a late Worker start, recover readiness only from the verified
    /// current process log. Earlier resets and boot signals are not replayed.
    func currentLifetimeReady(pid: Int32?) -> Bool {
        guard let lines = BackendLogTail<HadesRunLogEvent>.currentLifetimeLines(url: logURL, pid: pid) else { return false }
        let parser = Parser()
        var ready = false
        for line in lines {
            if line.contains("App.cpp:") && line.contains("Shutting down") { ready = false }
            switch parser.parse(line) {
            case .bootReady, .mainMenu, .roomLoaded: ready = true
            case .runtimeReset, .roomTransitionStarted: ready = false
            case nil: break
            }
        }
        return ready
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

    /// Host process replacement retires queued delivery before a new cursor is installed.
    @discardableResult
    func targetLifetimeChanged(running: Bool) -> HadesRunLogEvent? {
        watcher.targetLifetimeChanged(running: running)
        defer { initialLogURL = nil }
        // Core primes its first cursor at EOF. Only when opening on an
        // existing game, recover the latest unfinished scene from complete
        // lines. Never replay launch signals or reuse the file on replacement.
        guard running, let url = initialLogURL else { return nil }
        let parser = Parser()
        var pendingReset = false
        var recovered: HadesRunLogEvent?
        BackendLogTail<HadesRunLogEvent>.newestCompleteLines(url: url) { line in
            if line.contains("App.cpp:") && line.contains("Shutting down") {
                pendingReset = false
                return false
            }
            if line.contains("App.cpp:") && line.contains("App Initialize") { return false }
            // Teardown after shutdown is not the next process's reset.
            if line.contains("Lua interface destroyed") { pendingReset = true }
            else if let event = parser.parse(line) {
                if pendingReset { recovered = .runtimeReset }
                else {
                    switch event {
                    case .mainMenu, .runtimeReset, .roomTransitionStarted: recovered = event
                    case .bootReady, .roomLoaded: break
                    }
                }
                return false
            }
            return true
        }
        return recovered ?? (pendingReset ? .runtimeReset : nil)
    }
}

#endif
