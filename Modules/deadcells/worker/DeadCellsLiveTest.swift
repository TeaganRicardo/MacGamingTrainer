#if canImport(Darwin)
import Darwin
import Foundation

/// A hand-run test of the Direct route against the installed game, for the
/// owner's first real attach (evidence/direct-live-test.md). The product never
/// runs it: its worker has no live route. Each step writes one JSON object to
/// standard output. Nothing is retried: an unknown outcome stays recorded in
/// the worker's own journal and fences the game process until it restarts.
enum DeadCellsLiveTest {
    static let prefix = "--direct-live-test="
    static let mainQueue = "com.apple.main-thread"

    enum Step: Equatable { case status, gold(DeadCellsLiveWrite) }

    /// 0 passed; 1 a definite failure, in which nothing unknown happened;
    /// 2 an unknown outcome, after which the game must restart. 64 is usage.
    static let passed: Int32 = 0, failed: Int32 = 1, unknown: Int32 = 2

    /// `status`, or `gold:<value>` within the consumer's range; nil otherwise.
    static func parse(_ argument: String) -> Step? {
        guard argument.hasPrefix(prefix) else { return nil }
        let value = argument.dropFirst(prefix.count)
        if value == "status" { return .status }
        guard value.hasPrefix("gold:"), let gold = Int(value.dropFirst("gold:".count)),
              let write = DeadCellsLiveWrite.money(gold) else { return nil }
        return .gold(write)
    }

    /// Status: locate, attach on first use, bootstrap and read. Gold: the
    /// same, then one write in the run that read observed and one more read.
    static func run(_ argument: String) -> Int32 {
        guard let step = parse(argument) else {
            fputs("usage: \(CommandLine.arguments[0]) <module.json> \(prefix)status | \(prefix)gold:<0-"
                  + "\(DeadCellsLiveWrite.moneyRange.upperBound)>\n", stderr)
            return EX_USAGE
        }
        // A closed output must not end this process in the middle of an exchange.
        signal(SIGPIPE, SIG_IGN)
        guard let home = ProcessInfo.processInfo.environment["HOME"] else {
            emit(["step": "open", "ok": false, "error": ["code": "invalid_request", "diagnostic": "HOME is not set."]])
            return failed
        }
        let route: DeadCellsDirectRoute
        // The worker's own data directory, so its recovery journal fences this game too.
        do { route = try DeadCellsDirectRoute(dataDirectory: WorkerMain.dataDirectory(home: home)) } catch {
            emit(["step": "open", "ok": false, "error": describe(error)])
            return failed
        }
        defer { route.close() }

        let status = perform("status", route) { try route.observe() }
        guard case let .success(read) = status else { return exitStatus(status) }
        guard case let .gold(write) = step else {
            if case .stopped = read { return failed }
            return passed
        }
        let value = Int(write.argument)
        guard case let .ready(_, before) = read else {
            emit(["step": "set_gold", "ok": false, "requested": value, "skipped": true,
                  "reason": "Status did not reach ready, so nothing was written. Start a run first."])
            return failed
        }
        let original = Int(before.money)
        let undo = prefix + "gold:\(original)"
        let written = perform("set_gold", route, ["requested": value, "goldBefore": original, "undo": undo]) {
            try route.set(write)
        }
        guard case .success = written else { return exitStatus(written) }
        let verify = perform("verify", route, ["requested": value]) { try route.observe() }
        guard case let .success(after) = verify else { return exitStatus(verify) }
        var reported: Int?
        if case let .ready(_, receipt) = after { reported = Int(receipt.money) }
        let matches = reported == value
        var result: [String: Any] = ["step": "result", "ok": matches, "requested": value, "goldBefore": original,
                                     "undo": undo]
        result["reported"] = reported
        emit(result)
        return matches ? passed : failed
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

    private static func perform(_ name: String, _ route: DeadCellsDirectRoute, _ fields: [String: Any] = [:],
                                _ body: () throws -> DeadCellsLiveRead) -> Result<DeadCellsLiveRead, Error> {
        let started = ContinuousClock.now
        let outcome: Result<DeadCellsLiveRead, Error>
        do { outcome = .success(try body()) } catch { outcome = .failure(error) }
        var line = fields
        line["step"] = name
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
        case let .waiting(pid): return ["phase": "waiting", "pid": Int(pid)]
        case let .ready(pid, receipt):
            var line = receipt.live(pid: pid)
            line["gold"] = Int(receipt.money)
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
