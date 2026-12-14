import Foundation
import TrainerCore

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

    private let watcher: TrainerFileLogWatcher<HadesRunLogEvent>
    private var initialLogURL: URL?

    init(
        directoryURL: URL? = nil,
        deliver: @escaping (@escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) },
        onEvent: @escaping (HadesRunLogEvent) -> Void
    ) {
        let support = directoryURL ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Supergiant Games/Hades", isDirectory: true)
        initialLogURL = support.appendingPathComponent("Hades.log")
        let parser = Parser()
        self.watcher = TrainerFileLogWatcher(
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
        guard running, let url = initialLogURL,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              var end = data.lastIndex(of: 0x0A) else { return nil }
        let parser = Parser()
        var pendingReset = false
        while end > data.startIndex {
            let start = data[..<end].lastIndex(of: 0x0A).map { $0 + 1 } ?? data.startIndex
            let line = String(decoding: data[start..<end], as: UTF8.self)
            if line.contains("App.cpp:") && line.contains("Shutting down") { return nil }
            if line.contains("App.cpp:") && line.contains("App Initialize") { break }
            // Teardown after shutdown is not the next process's reset.
            if line.contains("Lua interface destroyed") {
                pendingReset = true
            } else if let event = parser.parse(line) {
                if pendingReset { return .runtimeReset }
                switch event {
                case .mainMenu, .runtimeReset, .roomTransitionStarted: return event
                case .bootReady, .roomLoaded: return nil
                }
            }
            guard start > data.startIndex else { break }
            end = start - 1
        }
        return pendingReset ? .runtimeReset : nil
    }
}
