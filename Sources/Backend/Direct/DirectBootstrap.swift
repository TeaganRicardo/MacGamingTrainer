import Foundation

#if canImport(Darwin)
import Darwin

/// One bootstrap request handed from a worker to its short-lived child copy.
struct DirectBootstrapRequest: Decodable {
    let id: String
    let pid: Int32
    let identity: String
    let executable: String
    let socketPath: String
    let milliseconds: Int

    var isCurrent: Bool {
        guard let path = TrainerTargetExecutable.path(for: pid) else { return false }
        return TrainerTargetExecutable(path).url.path == TrainerTargetExecutable(executable).url.path &&
            ProcessLifetime.identify(pid)?.same(ProcessLifetime(pid: pid, identity: identity)) == true
    }
}

/// A definite refusal from a Core Direct bootstrap primitive.
/// Only `outcome_unknown` (`tainted == true`) taints the target process.
struct DirectBootstrapRefusal: Error, Equatable {
    let code: String
    let tainted: Bool
    let diagnostic: String?

    init(code: String, tainted: Bool = false, diagnostic: String? = nil) {
        self.code = code
        self.tainted = tainted
        self.diagnostic = diagnostic
    }

    static let incompatible = DirectBootstrapRefusal(code: "incompatible")
    static func incompatible(_ diagnostic: String?) -> DirectBootstrapRefusal {
        DirectBootstrapRefusal(code: "incompatible", diagnostic: diagnostic)
    }
    static func notConnected(_ diagnostic: String? = nil) -> DirectBootstrapRefusal {
        DirectBootstrapRefusal(code: "not_connected", diagnostic: diagnostic)
    }
    static func attachDenied(_ diagnostic: String? = nil) -> DirectBootstrapRefusal {
        DirectBootstrapRefusal(code: "attach_denied", diagnostic: diagnostic)
    }
    static func runtimeNotReady(_ diagnostic: String? = nil) -> DirectBootstrapRefusal {
        DirectBootstrapRefusal(code: "runtime_not_ready", diagnostic: diagnostic)
    }
    static func debuggerStart(_ diagnostic: String? = nil) -> DirectBootstrapRefusal {
        DirectBootstrapRefusal(code: "debugger_start", diagnostic: diagnostic)
    }
    static func debuggerLost(_ diagnostic: String? = nil) -> DirectBootstrapRefusal {
        DirectBootstrapRefusal(code: "debugger_lost", diagnostic: diagnostic)
    }
    static func outcomeUnknown(_ diagnostic: String? = nil) -> DirectBootstrapRefusal {
        DirectBootstrapRefusal(code: "outcome_unknown", tainted: true, diagnostic: diagnostic)
    }
}

/// Lowercase hex bytes the main executable must hold at an offset.
struct DirectBootstrapCodeCheck: Equatable {
    let rva: UInt64
    let hex: String
    let label: String?

    init(rva: UInt64, hex: String, label: String? = nil) {
        self.rva = rva
        self.hex = hex
        self.label = label
    }
}

/// Shared one-shot child-process wire protocol for the two Core Direct
/// bootstrap primitives (`RosettaDirectBootstrap` and `Arm64MachBootstrap`).
enum DirectBootstrapWire {
    /// Answer the one request on standard input and hold exit until stdin EOF.
    static func serve(_ perform: (DirectBootstrapRequest) -> [String: Any]) -> Int32 {
        // A parent that gives up must not interrupt releasing the target or answering.
        signal(SIGTERM, SIG_IGN)
        signal(SIGPIPE, SIG_IGN)
        guard let line = readLine(),
              let request = try? JSONDecoder().decode(DirectBootstrapRequest.self, from: Data(line.utf8)) else {
            return EX_DATAERR
        }
        guard var reply = try? JSONSerialization.data(withJSONObject: perform(request)) else { return EX_SOFTWARE }
        reply.append(10)
        try? FileHandle.standardOutput.write(contentsOf: reply)
        while readLine() != nil {}
        return 0
    }

    static func reply(
        to request: DirectBootstrapRequest,
        refusal: DirectBootstrapRefusal?,
        released: Bool = true,
        boundaryThread: [String: Any]? = nil
    ) -> [String: Any] {
        let state: [String: Any] = [
            "pid": released ? NSNull() : request.pid,
            "pendingResumePid": NSNull(),
            "cleanupPending": !released,
            "tainted": refusal?.tainted == true,
        ]
        var answer: [String: Any] = ["id": request.id, "state": state]
        if let refusal {
            var error: [String: Any] = ["code": refusal.code]
            if let diagnostic = refusal.diagnostic { error["diagnostic"] = diagnostic }
            answer["error"] = error
        } else {
            answer["result"] = true
        }
        if let boundaryThread {
            answer["boundaryThread"] = boundaryThread
        }
        return answer
    }
}
#endif

/// Shared one-shot child-process handoff for `--bootstrap-mailbox` workers.
final class DirectBootstrapBridge {
    static let mode = "--bootstrap-mailbox"
    private let child = MailboxBootstrapChild()

    func handoff(_ request: MailboxBootstrapRequest, target: BackendTarget) throws -> [String: Any] {
        try child.handoff(request, target: target, mode: Self.mode)
    }
}

extension Data {
    mutating func mgtPut<Value>(_ value: Value, at offset: Int) {
        Swift.withUnsafeBytes(of: value) { bytes in
            precondition(offset >= 0 && offset <= count && count - offset >= bytes.count)
            replaceSubrange(offset..<(offset + bytes.count), with: bytes)
        }
    }

    /// The terminating zero comes from the cleared buffer.
    mutating func mgtPut(_ text: String, at offset: Int) {
        let utf8 = Data(text.utf8)
        precondition(offset >= 0 && offset <= count && count - offset >= utf8.count)
        replaceSubrange(offset..<(offset + utf8.count), with: utf8)
    }
}
