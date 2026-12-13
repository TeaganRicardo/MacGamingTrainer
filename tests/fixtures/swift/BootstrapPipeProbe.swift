import Foundation

// A second copy of this test binary only. No target, debugger or real mailbox.
func scriptedChild(_ root: URL, mode: String) throws {
    signal(SIGPIPE, SIG_IGN)
    let output = FileHandle.standardOutput
    let trace = root.appendingPathComponent(mode)
    try output.write(contentsOf: Data([1]))
    let envelope = try BackendFiles.json(Data(readLine()!.utf8))
    let id = envelope["id"] as! String
    try Data(id.utf8).write(to: trace)
    var reply = try JSONSerialization.data(withJSONObject: [
        "id": mode == "pipe-wrong" ? "other" : id, "result": true,
        "state": ["pid": NSNull(), "pendingResumePid": NSNull(), "cleanupPending": false, "tainted": false]
    ])
    if mode == "pipe-held" || mode == "pipe-late" {
        // Only EOF from the parent's deadline can release the withheld reply.
        try require(readLine() == nil)
        if mode == "pipe-held" { return }
        Thread.sleep(forTimeInterval: 0.05)
        reply.append(10)
        do { try output.write(contentsOf: reply); fatalError("late frame still had a reader") }
        catch { try reply.write(to: trace.appendingPathExtension("late")) }
        return
    }
    if mode == "pipe-over" || mode == "pipe-limit" {
        reply.append(Data(repeating: 32, count: (mode == "pipe-over" ? 512 : 511) - reply.count))
    }
    if mode == "pipe-split" {
        try output.write(contentsOf: reply.prefix(7))
        reply.removeFirst(7)
        Thread.sleep(forTimeInterval: 0.02)
    }
    if mode != "pipe-eof" { reply.append(10) }
    try output.write(contentsOf: reply)
    if mode == "pipe-eof" { return }
    try require(readLine() == nil)
}

func checkChildPipes(_ root: URL, target: BackendTarget) throws {
    for mode in ["pipe-split", "pipe-held", "pipe-late", "pipe-delayed-return", "pipe-eof", "pipe-wrong",
                 "pipe-limit", "pipe-over",
                 "no-reader", "wrong-request", "oversized-request", "partial-write", "blocked", "rebound",
                 "replaced", "confirmed"] {
        let exclusive = ["no-reader", "partial-write", "replaced", "pipe-held"].contains(mode)
        let codec: JournalFormat = exclusive ? .singleRequest(version: 2) : .receipts(version: 1)
        let journal = RuntimeRecoveryJournal(path: root.appendingPathComponent(UUID().uuidString), codec: codec)
        var preserved: Data?
        if mode == "confirmed" {
            let prior = try journal.begin(target.lifetime, method: "prior")
            try journal.finish(prior, outcome: .confirmed, receipt: ["actionOutcome": "completed"])
            preserved = try Data(contentsOf: journal.path)
        }
        let session = RuntimeTargetSession<Bool, Int>(journal: journal, desired: true)
        let owner = try session.bind(target)
        let input = Pipe(), output = Pipe()
        let child = Process()
        let done = DispatchSemaphore(value: 0)
        var filled = 0
        let hasChild = mode.hasPrefix("pipe-")
        if hasChild {
            child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            child.arguments = [root.path, mode]
            child.standardInput = input
            child.standardOutput = output
            child.terminationHandler = { _ in done.signal() }
            try child.run()
            try require(try output.fileHandleForReading.read(upToCount: 1) == Data([1]))
        } else if mode == "blocked" {
            let fd = input.fileHandleForWriting.fileDescriptor
            try require(fcntl(fd, F_SETFL, O_NONBLOCK) == 0)
            var bytes = [UInt8](repeating: 32, count: 4096)
            while true {
                let count = write(fd, &bytes, 4096)
                if count < 0 && errno == EAGAIN { break }
                try require(count > 0)
                filled += count
            }
        } else if mode == "no-reader" {
            try input.fileHandleForReading.close()
        }
        let partial = mode == "partial-write"
        let pipes = MailboxBootstrapPipes(toChild: input, fromChild: output,
                                           maximumLineBytes: partial ? 524288 : 512)
        let start = ContinuousClock.now
        let budget: Duration = partial ? .milliseconds(600) : .milliseconds(200)
        var sentID = ""
        var heldDecodedReply = false
        let result = try session.bootstrapMailbox(owner, method: "bootstrap", socketPath: "/unused",
            deadline: start.advanced(by: budget), allowConfirmed: mode == "confirmed",
            current: { target.lifetime }) { request in
            try require(sentID.isEmpty)
            sentID = request.id
            let wrong = ["wrong-request", "rebound", "replaced", "confirmed"].contains(mode)
            var frame = try JSONSerialization.data(withJSONObject: ["id": wrong ? "other" : request.id])
            if partial { frame.append(Data(repeating: 32, count: 400000)) }
            if mode == "oversized-request" { frame.append(Data(repeating: 32, count: 512)) }
            frame.append(10)
            if mode == "rebound" { _ = try session.bind(target) }
            if mode == "replaced" {
                let next = try session.bind(BackendTarget(lifetime: .init(pid: target.lifetime.pid, identity: "new"),
                                                         executable: target.executable))
                try session.observe(1, for: next, verifiedReady: true)
                _ = try session.begin(next, method: "bootstrap")
                preserved = try Data(contentsOf: journal.path)
            }
            defer {
                do { _ = try pipes.exchange(request, frame: frame); fatalError("second exchange") }
                catch let error as POSIXError where error.code == .EBADF {}
                catch { fatalError("reused pipe: \(error)") }
            }
            let reply = try pipes.exchange(request, frame: frame)
            if mode == "pipe-delayed-return" {
                // The child delivered a complete, valid receipt. Hold publication,
                // not transport, until after the original caller deadline.
                try require(reply["id"] as? String == sentID && reply["result"] as? Bool == true)
                heldDecodedReply = true
                while ContinuousClock.now < request.deadline { Thread.sleep(forTimeInterval: 0.005) }
            }
            return reply
        }
        try require(heldDecodedReply == (mode == "pipe-delayed-return"))
        let elapsed = start.duration(to: .now)
        try require(elapsed < .seconds(2) && !session.ready)
        print("child_pipe", mode, result, elapsed)
        if hasChild {
            try require(done.wait(timeout: .now() + 2) == .success && child.terminationStatus == 0)
            let trace = root.appendingPathComponent(mode)
            try require(try String(contentsOf: trace, encoding: .utf8) == sentID)
            if mode == "pipe-late" {
                let late = try BackendFiles.json(Data(contentsOf: trace.appendingPathExtension("late")))
                try require(late["id"] as? String == sentID && late["result"] as? Bool == true)
            }
        } else if mode != "no-reader" {
            let bytes = input.fileHandleForReading.readDataToEndOfFile()
            try require(partial ? (1..<400000).contains(bytes.count) : bytes.count == filled)
        }
        switch mode {
        case "confirmed", "replaced":
            try require(result == (mode == "confirmed" ? .notSent : .unknown))
            try require(try Data(contentsOf: journal.path) == preserved)
        case "no-reader", "wrong-request", "oversized-request", "blocked":
            try require(try result == .notSent && journal.read() == nil)
        case "pipe-split", "pipe-limit":
            try require(try result == .released && journal.read() == nil)
        default:
            try require(result == .unknown)
            let rows = try journal.read()!.requests
            try require(rows.count == 1 && rows[0].outcome == .unknown)
            let next = try session.bind(target)
            try session.observe(7, for: next, verifiedReady: true)
            try require(!session.ready)
            do { _ = try session.begin(next, method: "write"); fatalError("write admitted") }
            catch RecoveryFailure.unknown {}
        }
    }
}
