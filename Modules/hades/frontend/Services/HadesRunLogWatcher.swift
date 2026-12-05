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
        private var roomLoadPending = false
        private var shuttingDown = false

        func reset() {
            bootReadyEmitted = false
            runtimeResetPending = false
            roomLoadPending = false
            shuttingDown = false
        }

        func parse(_ rawLine: String) -> HadesRunLogEvent? {
            let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
            if line.contains("App.cpp:") && line.contains("Shutting down") {
                shuttingDown = true
                runtimeResetPending = false
                roomLoadPending = false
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
                roomLoadPending = false
                runtimeResetPending = false
                return .mainMenu
            }
            if line.contains("World::Begin()") {
                roomLoadPending = true
                return .roomTransitionStarted
            }
            if (runtimeResetPending || roomLoadPending)
                && (line.contains("end of postLoadTask") || line.contains("Finished PostLaod")) {
                runtimeResetPending = false
                roomLoadPending = false
                return .roomLoaded
            }
            return nil
        }
    }

    private let watcher: TrainerFileLogWatcher<HadesRunLogEvent>

    init(
        directoryURL: URL? = nil,
        deliver: @escaping (@escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) },
        onEvent: @escaping (HadesRunLogEvent) -> Void
    ) {
        let support = directoryURL ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Supergiant Games/Hades", isDirectory: true)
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
    func targetLifetimeChanged(running: Bool) {
        watcher.targetLifetimeChanged(running: running)
    }
}
