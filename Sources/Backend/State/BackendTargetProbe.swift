#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import Foundation

enum BackendTargetError: Error {
    case invalidManifest, ambiguous, identityUnavailable, replaced
}

struct BackendTarget {
    let lifetime: ProcessLifetime
    let executable: TrainerTargetExecutable

    /// A path observation cannot bridge two different process lifetimes.
    func currentLifetime(
        identify: (pid_t) -> ProcessLifetime? = ProcessLifetime.identify,
        path: (pid_t) -> String? = TrainerTargetExecutable.path
    ) -> ProcessLifetime? {
        guard let before = identify(lifetime.pid), before.same(lifetime),
              let actual = path(lifetime.pid), TrainerTargetExecutable(actual).url == executable.url,
              let after = identify(lifetime.pid), after.same(lifetime) else { return nil }
        return after
    }
}

/// Use the native kernel start time to produce the same normalized UTC
/// identity as core.runtime_recovery. No per-PID ps process or locale state.
extension ProcessLifetime {
    static func identify(_ pid: pid_t) -> Self? {
        #if canImport(Darwin)
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        let date = Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec))
        return Self(pid: pid, identity: prefix + formatter.string(from: date))
        #else
        return nil
        #endif
    }
}

struct BackendTargetProbe {
    struct Candidate {
        let pid: pid_t
        let command: String
    }

    private let processName: String
    private let bundleID: String
    private let suffix: String
    private let candidates: () throws -> [Candidate]
    private let path: (pid_t) -> String?
    private let identify: (pid_t) -> ProcessLifetime?

    init(
        targetApplication: [String: Any],
        candidates: @escaping () throws -> [Candidate] = BackendTargetProbe.snapshot,
        path: @escaping (pid_t) -> String? = TrainerTargetExecutable.path,
        identify: @escaping (pid_t) -> ProcessLifetime? = ProcessLifetime.identify
    ) throws {
        processName = (targetApplication["processName"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        bundleID = (targetApplication["bundleIdentifier"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = (targetApplication["executablePathSuffix"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        suffix = String(raw.drop(while: { $0 == "/" }))
        guard !suffix.isEmpty || !bundleID.isEmpty else { throw BackendTargetError.invalidManifest }
        self.candidates = candidates
        self.path = path
        self.identify = identify
    }

    private static func snapshot() throws -> [Candidate] {
        #if canImport(Darwin)
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        var pids = [pid_t](repeating: 0, count: Int(estimate) + 64)
        let count = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard count > 0, count < pids.count else { throw BackendTargetError.identityUnavailable }
        var name = [CChar](repeating: 0, count: 256)
        return pids.prefix(Int(count)).compactMap { pid in
            let length = proc_name(pid, &name, UInt32(name.count))
            guard length > 0 else { return nil }
            let command = String(decoding: name.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
            return Candidate(pid: pid, command: command)
        }
        #else
        throw BackendTargetError.identityUnavailable
        #endif
    }

    private func matches(_ candidate: Candidate) -> Bool {
        let expected = suffix.isEmpty ? processName : (suffix as NSString).lastPathComponent
        let name = (candidate.command as NSString).lastPathComponent
        return expected.isEmpty || name == expected || expected.count >= 15 && name.hasPrefix(expected.prefix(15))
    }

    private func resolve(_ candidate: Candidate) -> TrainerTargetExecutable? {
        if let resolved = path(candidate.pid) { return TrainerTargetExecutable(resolved) }
        // A relative command is relative to the other process's working directory.
        guard !suffix.isEmpty, candidate.command.hasPrefix("/"), candidate.command.hasSuffix("/" + suffix) else {
            return nil
        }
        return TrainerTargetExecutable(candidate.command)
    }

    func isRunning() throws -> Bool {
        try candidates().contains { row in
            let alias = !row.command.hasPrefix("/") && (row.command as NSString).lastPathComponent == processName
            guard matches(row) || alias else { return false }
            guard let executable = resolve(row) else { return suffix.isEmpty }
            return executable.matches(suffix: suffix, bundleID: bundleID, processName: processName, presenceOnly: true)
        }
    }

    private func select<T>(_ project: (pid_t, ProcessLifetime?, TrainerTargetExecutable) throws -> T) throws -> T? {
        var found: T?
        for row in try candidates() where matches(row) {
            let start = identify(row.pid)
            guard let executable = resolve(row),
                  executable.matches(suffix: suffix, bundleID: bundleID, processName: processName) else { continue }
            guard found == nil else { throw BackendTargetError.ambiguous }
            found = try project(row.pid, start, executable)
        }
        return found
    }

    /// Presence only: an observed PID need not have a verifiable start time.
    /// Never hand out the executable or a binding from this query.
    func observedApplication() throws -> (lifetime: ProcessLifetime, bundle: URL?)? {
        let selected = try select { pid, start, executable in
            (start ?? ProcessLifetime(pid: pid, identity: nil), executable.bundle)
        }
        guard let (owner, bundle) = selected else { return nil }
        // A PID recycled during discovery cannot authorize reuse of an earlier snapshot.
        if owner.identity != nil, identify(owner.pid)?.same(owner) != true {
            return (ProcessLifetime(pid: owner.pid, identity: nil), nil)
        }
        return (owner, bundle)
    }

    /// The module checks its build evidence using the selected path. Recheck
    /// lifetime and path after that work, before handing off the verified target.
    func locate(verifyBuild: (BackendTarget) throws -> Void) throws -> BackendTarget? {
        let selected = try select { _, start, executable in
            guard let start else { throw BackendTargetError.identityUnavailable }
            return BackendTarget(lifetime: start, executable: executable)
        }
        guard let found = selected else { return nil }
        try verifyBuild(found)
        guard found.currentLifetime(identify: identify, path: path) != nil else {
            throw BackendTargetError.replaced
        }
        return found
    }
}
