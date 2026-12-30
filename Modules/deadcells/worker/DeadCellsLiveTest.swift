#if canImport(Darwin)
import Darwin
import Foundation

/// A hand-run test of the Direct route against the installed game, for the
/// owner's first real attach (evidence/direct-live-test.md). The product Worker
/// uses its normal live route; this diagnostic runs only with the explicit
/// test argument. Each step writes one JSON object to standard output. Nothing
/// is retried: an unconfirmed write stays recorded in the worker's journal.
/// A broken or unfinished transport may still require a game restart.
enum DeadCellsLiveTest {
    static let prefix = "--direct-live-test="
    static let mainQueue = "com.apple.main-thread"

    /// Diagnostic status preserves the bootstrap-thread evidence; revert is the
    /// explicit native overlay removal not offered by ordinary Pack Disconnect.
    /// Gameplay writes use the real declared Pack commands, not this helper.
    static let passed: Int32 = 0, failed: Int32 = 1, unknown: Int32 = 2

    static func run(_ argument: String) -> Int32 {
        let step = String(argument.dropFirst(prefix.count))
        guard argument.hasPrefix(prefix), ["status", "revert"].contains(step) else {
            fputs("usage: \(CommandLine.arguments[0]) <module.json> \(prefix)status | \(prefix)revert\n", stderr)
            return EX_USAGE
        }
        // A closed output must not end this process in the middle of an exchange.
        signal(SIGPIPE, SIG_IGN)
        guard let home = ProcessInfo.processInfo.environment["HOME"] else {
            emit(["step": "open", "ok": false, "error": ["code": "invalid_request", "diagnostic": "HOME is not set."]])
            return failed
        }
        let route: DeadCellsDirectRoute
        // The production worker's data directory retains the same recovery evidence.
        do { route = try DeadCellsDirectRoute(dataDirectory: WorkerMain.dataDirectory(home: home)) } catch {
            emit(["step": "open", "ok": false, "error": describe(error)])
            return failed
        }
        defer { route.close() }

        let status = perform("status", route) { try route.observe(attaching: true) }
        guard case let .success(read) = status else { return exitStatus(status) }
        if case .stopped = read { return failed }
        guard step == "revert" else { return passed }
        let started = ContinuousClock.now
        do {
            let reverted = try route.revert()
            emit(["step": "revert", "ok": true, "revertedCount": Int(reverted),
                  "elapsedMs": Int(started.duration(to: .now) / .milliseconds(1))])
            return passed
        } catch {
            emit(["step": "revert", "ok": false, "error": describe(error)])
            return exitStatus(.failure(error))
        }
    }

    /// Whether the thread that stopped at SDL_GL_SwapWindow is the process's
    /// main thread, by the dispatch queue debugserver reported for it. Nil when
    /// it reported none.
    static func mainThread(_ boundary: [String: Any]) -> Bool? {
        func main(_ stop: Any?) -> Bool? {
            guard let stop = stop as? [String: Any] else { return nil }
            if let queue = stop["queue"] as? String { return queue == mainQueue }
            if let serial = stop["queueSerial"] as? String { return serial == "1" }
            return nil
        }
        if let chosen = main(boundary["chosen"]) { return chosen }
        // Another thread stopped there, and it is the main one.
        if main(boundary["lastOther"]) == true { return false }
        return nil
    }

    private static func perform(_ name: String, _ route: DeadCellsDirectRoute,
                                _ body: () throws -> DeadCellsLiveRead) -> Result<DeadCellsLiveRead, Error> {
        let started = ContinuousClock.now
        let outcome: Result<DeadCellsLiveRead, Error>
        do { outcome = .success(try body()) } catch { outcome = .failure(error) }
        var line: [String: Any] = ["step": name]
        switch outcome {
        case let .success(read):
            line.merge(describe(read)) { _, new in new }
            if case .stopped = read {
                line["ok"] = false
                line["reason"] = "No running Dead Cells was found."
            } else {
                line["ok"] = true
            }
        case let .failure(error):
            line["ok"] = false
            line["error"] = describe(error)
            line["pid"] = route.locatedPID.map { Int($0) }
        }
        line["elapsedMs"] = Int(started.duration(to: .now) / .milliseconds(1))
        if name == "status" {
            // Null when no first connection answered: a mailbox already in the
            // game was reused, or the bootstrap gave no reply.
            if let boundary = route.boundaryThread {
                line["boundaryThread"] = boundary
                let verdict = mainThread(boundary)
                line["mainThread"] = verdict.map { $0 as Any } ?? NSNull()
            } else {
                line["boundaryThread"] = NSNull()
                line["mainThread"] = NSNull()
            }
        }
        emit(line)
        return outcome
    }

    private static func exitStatus(_ outcome: Result<DeadCellsLiveRead, Error>) -> Int32 {
        guard case let .failure(error) = outcome else { return passed }
        if error is DeadCellsLiveStale { return failed }
        guard let failure = error as? WorkerFailure else { return unknown }
        return failure.outcomeUnknown || failure.code == "restart_required" ? unknown : failed
    }

    /// What the game reported, in the worker's live-state shape, and gold.
    private static func describe(_ read: DeadCellsLiveRead) -> [String: Any] {
        switch read {
        case .stopped: return ["phase": "stopped"]
        case let .waiting(pid, _): return ["phase": "waiting", "pid": Int(pid)]
        case let .ready(pid, receipt):
            var line = receipt.live(pid: pid)
            line["gold"] = Int(receipt.money)
            line["tokenCount"] = receipt.rawTokens.count
            if let inv = receipt.fieldToken("invincible"), let infGold = receipt.fieldToken("infiniteGold") {
                line["toggles"] = ["invincible": inv, "infiniteGold": infGold]
            }
            return line
        }
    }

    private static func describe(_ error: Error) -> [String: Any] {
        if let failure = error as? WorkerFailure { return failure.fields }
        if let stale = error as? DeadCellsLiveStale {
            return ["code": "stale_run", "presentation": "deadcells.live.staleRun", "runId": Int(stale.receipt.runID),
                    "diagnostic": "The run changed first: the consumer read the new run and wrote nothing."]
        }
        return ["code": "unexpected", "diagnostic": String(describing: error)]
    }

    private static func emit(_ line: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(line),
              var data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]) else {
            fputs("Cannot encode the \(line["step"] ?? "") step report.\n", stderr)
            return
        }
        data.append(10)
        try? FileHandle.standardOutput.write(contentsOf: data)
    }
}
#endif
