import Foundation
import TrainerCore

enum Hades2RunLogEvent: Equatable, Sendable {
    case mainMenu
    case runtimeReset
    case runtimeReady
}

/// Hades-specific lifecycle signal. It watches the game's own log writes
/// instead of polling the process or crossing an LLDB boundary on a timer.
final class Hades2RunLogWatcher {
    private final class Parser {
        private var runtimeResetPending = false

        func reset() {
            runtimeResetPending = false
        }

        func parse(_ line: String) -> Hades2RunLogEvent? {
            if line.contains("Loading package: MainMenu.pkg") {
                return .mainMenu
            }
            if line.contains("App.Reset Start") || line.contains("Lua interface destroyed") {
                if !runtimeResetPending {
                    runtimeResetPending = true
                    return .runtimeReset
                }
                return nil
            }
            if runtimeResetPending && line.contains("Finished loadScreen onExit") {
                runtimeResetPending = false
                return .runtimeReady
            }
            return nil
        }
    }

    private let watcher: TrainerFileLogWatcher<Hades2RunLogEvent>

    init(
        directoryURL: URL? = nil,
        deliver: @escaping (@escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) },
        onEvent: @escaping (Hades2RunLogEvent) -> Void
    ) {
        let support = directoryURL ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Supergiant Games/Hades II", isDirectory: true)
        let parser = Parser()
        self.watcher = TrainerFileLogWatcher(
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
    func targetLifetimeChanged(running: Bool) {
        watcher.targetLifetimeChanged(running: running)
    }
}
