import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Schema 1 evidence, emitted only for a clean checkout with observed passing work.
enum Receipt {
    static let sha = "[0-9a-f]{40}"
    static let scopePattern = "[A-Za-z0-9_-]+"
    static let shardPattern = "[1-9][0-9]*/[1-9][0-9]*"
    static let positive = "[1-9][0-9]*"
    static let testPattern = #"(?:Modules/[A-Za-z0-9_-]+/)?tests/test_[A-Za-z0-9_.-]+\.py"#
    static let atom = "[A-Za-z0-9_.-]+"
    static let wrapper = "[A-Za-z0-9_./-]+"
    static let seconds = #"[0-9]+(?:\.[0-9]+)?s"#
    static let maximum = 256 * 1024
    static let fm = FileManager.default

    static func checkout() throws -> String {
        let status = try command(["git", "status", "--porcelain=v1", "--untracked-files=no", "--ignore-submodules=none"])
        try require(trim(text(status)).isEmpty, "Tracked checkout is dirty")
        let identity = try lines(trim(text(command(["git", "rev-parse", "HEAD", "HEAD^{tree}"]))))
        try require(identity.count == 2 && identity.allSatisfy { matches(sha, $0) }, "Invalid Git checkout")
        return identity.joined(separator: ":")
    }
    static func fields(_ identity: String) -> Object {
        let pair = identity.split(separator: ":").map(String.init)
        return ["commit": pair[0], "tree": pair[1], "tracked_clean_before": true, "tracked_clean_after": true]
    }
    static func openWatchdog(_ path: URL) throws -> FileHandle {
        // Validate the opened object, not a prior pathname lookup. Nonblocking open
        // keeps malformed evidence such as a FIFO from stopping a report-only step.
        let descriptor = open(path.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw EvidenceError("Missing watchdog capture") }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
            _ = close(descriptor)
            throw EvidenceError("Watchdog capture is not a regular file")
        }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }
    static func bounded(_ path: URL, watchdog: Bool = false) throws -> String {
        let file = try watchdog ? openWatchdog(path) : FileHandle(forReadingFrom: path)
        defer { try? file.close() }
        let data = try file.read(upToCount: maximum + 1) ?? Data()
        try require(data.count <= maximum, "Evidence exceeds size limit")
        return try text(data)
    }
    static func save(_ path: URL, _ value: Object) throws {
        let data = try Data((receiptJSON(value) + "\n").utf8)
        try require(data.count <= maximum, "Receipt exceeds size limit")
        try data.write(to: path, options: .withoutOverwriting)
    }
    static func label(_ name: String, _ value: String) -> Bool {
        value.count <= 160 && matches(name == "wrapper_step" ? wrapper : atom, value)
    }
    static func watchdog(_ file: URL) throws -> [Object] {
        var records: [Object] = []
        for line in try lines(bounded(file, watchdog: true)) {
            let pair = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
            let phase: String
            switch pair.first ?? "" {
            case "macos_fixture_watchdog_start": phase = "start"
            case "macos_fixture_watchdog_done": phase = "done"
            default: continue
            }
            var fields: [String: String] = [:]
            for word in (pair.count == 2 ? pair[1] : "").split(whereSeparator: \.isWhitespace) {
                let parts = word.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                try require(parts.count == 2 && fields[parts[0]] == nil, "Invalid watchdog record")
                fields[parts[0]] = parts[1]
            }
            var mandatory: Set<String> = ["journey", "profile", "budget"]
            var optional: Set<String> = ["provisional", "wrapper_step"]
            if phase == "done" { mandatory.formUnion(["returncode", "elapsed"]); optional.insert("native_completion") }
            let names = Set(fields.keys)
            try require(mandatory.isSubset(of: names) && names.isSubset(of: mandatory.union(optional)), "Unexpected watchdog fields")
            try require(["true", "false"].contains(fields["provisional"] ?? "false"), "Invalid watchdog provisional status")
            var record: Object = ["phase": phase, "provisional": fields["provisional"] == "true"]
            for (key, value) in fields where key != "provisional" && key != "returncode" { record[key] = value }
            if phase == "done" {
                let value = fields["returncode"]!
                guard matches("-?[0-9]{1,10}", value), let code = Int(value) else { throw EvidenceError("Invalid watchdog return code") }
                record["returncode"] = code
            }
            records.append(record)
        }
        try validateWatchdog(records)
        return records
    }
    struct Watch: Hashable { let journey: String, profile: String, budget: String, provisional: Bool, wrapper: String? }
    static func validateWatchdog(_ records: [Object]) throws {
        var pending: [Watch: Int] = [:]
        for row in records {
            let phase: String = try checked(row["phase"], "Invalid watchdog phase")
            try require(phase == "start" || phase == "done", "Invalid watchdog phase")
            var mandatory: Set<String> = ["phase", "journey", "profile", "budget", "provisional"]
            var optional: Set<String> = ["wrapper_step"]
            if phase == "done" { mandatory.formUnion(["returncode", "elapsed"]); optional.insert("native_completion") }
            let keys = Set(row.keys)
            try require(mandatory.isSubset(of: keys) && keys.isSubset(of: mandatory.union(optional)), "Invalid watchdog evidence schema")
            for name in keys.intersection(["journey", "profile", "wrapper_step", "native_completion"]) {
                try require(label(name, checked(row[name], "Invalid watchdog label")), "Invalid watchdog label")
            }
            let budget: String = try checked(row["budget"], "Invalid watchdog duration")
            guard let provisional = strictBool(row["provisional"]), matches(seconds, budget) else { throw EvidenceError("Invalid watchdog result") }
            if phase == "done" {
                try require(matches(seconds, checked(row["elapsed"], "Invalid elapsed duration")) && strictInt(row["returncode"]) != nil, "Invalid watchdog result")
            }
            let id = Watch(journey: row["journey"] as! String, profile: row["profile"] as! String,
                           budget: budget, provisional: provisional, wrapper: row["wrapper_step"] as? String)
            if phase == "start" { pending[id, default: 0] += 1 }
            else {
                try require(pending[id, default: 0] > 0, "Unexpected watchdog result")
                pending[id, default: 0] -= 1
            }
        }
        try require(pending.values.allSatisfy { $0 == 0 }, "Missing terminal watchdog result")
    }
    static func scope(_ platform: String, _ scope: String, _ shard: String, _ before: String,
                      _ lanePath: String, _ outputPath: String) throws {
        try require(["linux", "macos"].contains(platform) && matches(scopePattern, scope) && matches(shardPattern, shard), "Invalid scope or shard")
        let lane = URL(fileURLWithPath: lanePath), output = URL(fileURLWithPath: outputPath)
        let plan = try lines(bounded(lane.appendingPathComponent("scheduled-tests")))
        let started = try lines(bounded(lane.appendingPathComponent("receipt-started")))
        let results = try lines(bounded(lane.appendingPathComponent("test-results")))
        try require(!plan.isEmpty && Set(plan).count == plan.count && plan.allSatisfy { matches(testPattern, $0) }
                    && started.sorted() == plan.sorted() && results.sorted() == plan.map { "pass\t" + $0 }.sorted(), "Incomplete test execution")
        var required: [String: [String: String]] = [:]
        if platform == "macos" {
            for row in try lines(bounded(lane.appendingPathComponent("numeric-contracts"))) {
                let parts = row.components(separatedBy: "\t")
                try require(parts.count == 3 && required[parts[0]] == nil && matches(testPattern, parts[0])
                            && matches(atom, parts[1]) && matches(atom, parts[2]), "Invalid native coverage declaration")
                required[parts[0]] = ["journey": parts[1], "completion": parts[2]]
            }
        }
        try require(before == checkout(), "Checkout changed while tests ran")
        let observe: [Object] = try plan.map { test in
            ["test": test, "started": true, "result": "pass", "watchdog": try watchdog(lane.appendingPathComponent("markers/" + test))]
        }
        let receipt: Object = ["platform": platform, "scope": scope, "shard": shard, "checkout": fields(before),
                               "plan": plan, "native_requirements": required.filter { plan.contains($0.key) }, "observe": observe]
        try validateScope(receipt)
        try fm.createDirectory(at: output, withIntermediateDirectories: true)
        try save(output.appendingPathComponent(scope + ".json"), receipt)
    }
    static func validateScope(_ lane: Object) throws {
        try require(exactKeys(lane, "platform", "scope", "shard", "checkout", "plan", "native_requirements", "observe"), "Unexpected scope receipt fields")
        let plan: [String] = try checked(lane["plan"], "Invalid scope test sequence")
        let observe: [Object] = try checked(lane["observe"], "Invalid scope test observations")
        let required: [String: [String: String]] = try checked(lane["native_requirements"], "Unexpected native requirements")
        try require(!plan.isEmpty && Set(plan).count == plan.count && plan.count == observe.count
                    && plan.allSatisfy { matches(testPattern, $0) } && Set(required.keys).isSubset(of: Set(plan)), "Invalid scope sequence")
        for (test, row) in zip(plan, observe) {
            try require(exactKeys(row, "test", "started", "result", "watchdog") && row["test"] as? String == test
                        && strictBool(row["started"]) == true && row["result"] as? String == "pass", "Scope does not record a passing test")
            let records: [Object] = try checked(row["watchdog"], "Invalid watchdog evidence")
            try validateWatchdog(records)
            if let entry = required[test] {
                try require(Set(entry.keys) == ["journey", "completion"] && entry.values.allSatisfy { matches(atom, $0) }
                            && records.contains { event in
                    event["phase"] as? String == "done" && strictInt(event["returncode"]) == 0
                    && event["journey"] as? String == entry["journey"] && event["native_completion"] as? String == entry["completion"]
                }, "Required native coverage is missing")
            }
        }
    }
    static func scopes(_ value: Any?) throws -> [String] {
        let result: [String] = try checked(value, "Invalid scope list")
        try require(!result.isEmpty && Set(result).count == result.count && result.allSatisfy { matches(scopePattern, $0) }, "Invalid scope list")
        return result
    }
    static func job(_ platform: String, _ folderPath: String, _ output: String, _ env: [String: String]) throws {
        func metadata(_ value: String, _ name: String, _ regex: String? = nil) throws -> String {
            try require(!value.isEmpty && value.unicodeScalars.count <= 1024
                        && !value.unicodeScalars.contains { $0.value < 32 && $0 != "\n" }
                        && (regex.map { matches($0, value) } ?? true), "Invalid CI \(name)")
            return value
        }
        func ci(_ key: String, _ pattern: String? = nil) throws -> String { try metadata(env[key] ?? "", key, pattern) }
        guard let workflow = ["linux": "linux-contracts.yml", "macos": "build2-macos.yml"][platform] else { throw EvidenceError("Invalid platform") }
        let path = ".github/workflows/" + workflow
        let repository = try ci("GITHUB_REPOSITORY", "[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+")
        let ref = try ci("GITHUB_WORKFLOW_REF"), runner = try ci("RUNNER_ENVIRONMENT")
        let bitrise = platform == "macos" && runner == "self-hosted"
            && env["MGT_MACOS_RUNNER_LABEL"] == "mgt-bitrise-mac" && env["RUNNER_ARCH"] == "ARM64"
        try require(ref.hasPrefix("\(repository)/\(path)@") && (runner == "github-hosted" || bitrise)
                    && env["RUNNER_OS"] == (platform == "linux" ? "Linux" : "macOS"), "Unexpected workflow or runner")
        let source = try scopes(json(ci("LANE_SCOPES")))
        let matrix: [Object] = try checked(json(ci("MGT_RECEIPT_MATRIX")), "Invalid test job matrix")
        let name = try ci("MGT_RECEIPT_LANE_NAME"), shard = env["LANE_SHARD"] ?? "1/1"
        try require(matches(shardPattern, shard) && !matrix.isEmpty, "Invalid test selection")
        var known: Set<[String]> = [], selected: [Object] = []
        for entry in matrix {
            try require(platform == "linux" ? exactKeys(entry, "name", "key", "scopes") : exactKeys(entry, "name", "shard", "scopes"), "Invalid matrix entry")
            let id: String = try checked(entry["name"], "Invalid matrix job name")
            let entryShard: String = platform == "linux" ? "1/1" : try checked(entry["shard"], "Invalid matrix shard")
            let entryScopes = try scopes(entry["scopes"])
            let key: String = platform == "linux" ? try checked(entry["key"], "Invalid matrix key") : "unused"
            try require(matches("[A-Za-z0-9_+: -]{1,128}", id) && matches(shardPattern, entryShard)
                        && matches("[A-Za-z0-9_+-]{1,128}", key) && known.insert([id, entryShard]).inserted, "Invalid matrix job identity")
            if id == name && entryShard == shard && entryScopes == source { selected.append(entry) }
        }
        let folder = URL(fileURLWithPath: folderPath)
        let paths = try fm.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".json") }
        try require(selected.count == 1 && Set(paths) == Set(source.map { $0 + ".json" }), "Missing, extra or unplanned scope evidence")
        let actual = try fields(checkout())
        try require(actual["commit"] as? String == ci("GITHUB_SHA", sha), "Wrong event checkout")
        let receipts: [Object] = try source.map { scope in
            let lane: Object = try checked(json(bounded(folder.appendingPathComponent(scope + ".json"))), "Invalid scope receipt")
            let physical: Object = try checked(lane["checkout"], "Invalid scope checkout")
            try require(lane["platform"] as? String == platform && lane["scope"] as? String == scope && lane["shard"] as? String == shard
                        && exactKeys(physical, "commit", "tree", "tracked_clean_before", "tracked_clean_after")
                        && physical["commit"] as? String == actual["commit"] as? String && physical["tree"] as? String == actual["tree"] as? String
                        && strictBool(physical["tracked_clean_before"]) == true && strictBool(physical["tracked_clean_after"]) == true, "Scope differs from job")
            try validateScope(lane)
            return lane
        }
        let snapshot: Object = try checked(json(env["MGT_SWIFT_TEST_JOB_TOOLCHAIN"] ?? "{}"), "Invalid toolchain")
        let identity: [String: String] = try checked(snapshot["identity"], "Invalid toolchain identity")
        func optional(_ key: String) throws -> Any {
            if (env[key] ?? "").isEmpty { return NSNull() }
            return try ci(key)
        }
        var runnerInfo: Object = try [
            "platform": platform, "environment": runner, "arch": ci("RUNNER_ARCH"),
            "image_os": optional("ImageOS"), "image_version": optional("ImageVersion"),
            "lang": ci("LANG"), "locale": ci("LC_ALL"), "language": ci("LANGUAGE"),
            "python": ci("MGT_RECEIPT_PYTHON"), "test_full": ci("MGT_CI_FULL", "[01]") == "1",
            "swift": metadata(identity["swiftc_version"] ?? "", "Swift version"),
        ]
        if bitrise { runnerInfo["pool_label"] = env["MGT_MACOS_RUNNER_LABEL"] }
        if platform == "macos" {
            runnerInfo["sdk"] = try metadata(identity["sdk_version"] ?? "", "SDK version")
            runnerInfo["sdk_build"] = try ci("MGT_RECEIPT_SDK_BUILD")
            runnerInfo["xcode"] = try ci("MGT_RECEIPT_XCODE")
        }
        let github: Object = try [
            "repository": repository, "repository_id": ci("GITHUB_REPOSITORY_ID", positive),
            "workflow_path": path, "workflow_ref": ref, "workflow_sha": ci("GITHUB_WORKFLOW_SHA", sha),
            "ref": ci("GITHUB_REF"), "run_id": ci("GITHUB_RUN_ID", positive),
            "run_attempt": ci("GITHUB_RUN_ATTEMPT", positive), "job": ci("GITHUB_JOB"),
            "check_run_id": ci("MGT_RECEIPT_CHECK_RUN_ID", positive),
            "event": ci("GITHUB_EVENT_NAME", "push|pull_request|schedule|workflow_dispatch"),
        ]
        let plan: Object = try ["base": ci("MGT_RECEIPT_PLAN_BASE", sha), "full": ci("MGT_RECEIPT_PLAN_FULL", "[01]") == "1",
                                "matrix": matrix, "selected": selected[0]]
        try save(URL(fileURLWithPath: output), ["schema": 1, "github": github, "runner": runnerInfo, "plan": plan, "scopes": receipts])
    }
}
