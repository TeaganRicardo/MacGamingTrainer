import Foundation

/// Linked in place of the platform dependencies only. The ordinary Host,
/// WorkerMain, HadesWorker, target selection and journal remain in the path.
enum HadesWorkerRuntime {
    static let home = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HOME"]!)
    static func direct(_ target: BackendTarget, game: UUID) throws -> any HadesDirectMailbox { OwnedMailbox(target.lifetime) }
    static var trace = [String]()

    static func record(_ event: String) throws {
        trace.append(event)
        try Data(trace.joined(separator: "\n").utf8).write(to: home.appendingPathComponent("trace"))
    }
}

private final class OwnedMailbox: HadesDirectMailbox {
    let owner: ProcessLifetime
    let socketPath = "owned"
    let home = HadesWorkerRuntime.home
    private var clockScenario: Bool { home.lastPathComponent == "clock-readback" }
    private var clockExit: Bool { home.lastPathComponent.hasPrefix("clock-exit-") }
    private var disconnectScenario: Bool { home.lastPathComponent.hasPrefix("disconnect-") }
    private var commandWrongID: Bool { home.lastPathComponent == "command-wrong-id" }
    private var metricScenario: Bool { home.lastPathComponent == "metric-preentry" }
    private lazy var speed = home.lastPathComponent == "clock-exit-refused" ? 2.5 : 1.0
    private var invincible = false
    private var configuredFeatures: HadesPreferences.Fields?

    init(_ owner: ProcessLifetime) { self.owner = owner }

    func ping(_ path: String, owner: ProcessLifetime, deadline: ContinuousClock.Instant) throws -> Bool {
        precondition(path == socketPath && self.owner.same(owner) && .now < deadline)
        try HadesWorkerRuntime.record("ping")
        return FileManager.default.fileExists(atPath: home.appendingPathComponent("received").path)
    }

    func bootstrap(_ request: MailboxBootstrapRequest) throws -> [String: Any] {
        precondition(owner.same(request.lifetime) && request.socketPath == socketPath)
        try HadesWorkerRuntime.record("bootstrap")
        var frame = try JSONSerialization.data(withJSONObject: ["id": request.id, "mode": "cold"])
        frame.append(10)
        return try MailboxBootstrapChild().exchange(request, frame: frame) { task in
            task.executableURL = home.appendingPathComponent("Child")
            task.currentDirectoryURL = home
            try task.run()
        } stillCurrent: { ProcessLifetime.identify(self.owner.pid)?.same(self.owner) == true }
    }

    func configure(_ id: String, features: HadesPreferences.Fields,
                   deadline: ContinuousClock.Instant) throws -> HadesColdConnect.Receipt {
        precondition(features["gameSpeed"] == nil && features["fullHealth"] != nil)
        configuredFeatures = features
        if disconnectScenario { invincible = features["invincibility"] as? Bool == true }
        return try receive(id, "configure", deadline)
    }

    func status(_ id: String, resuming: Bool, deadline: ContinuousClock.Instant) throws -> HadesColdConnect.Receipt {
        try receive(id, "status", deadline)
    }

    private func receive(_ id: String, _ method: String, _ deadline: ContinuousClock.Instant) throws -> HadesColdConnect.Receipt {
        precondition(.now < deadline)
        try HadesWorkerRuntime.record(method)
        if method == "spawn_reward" && home.lastPathComponent == "clock-exit-unknown" {
            throw POSIXError(.ETIMEDOUT)
        }
        let seq = HadesWorkerRuntime.trace.filter { $0 == "ack" }.count + 1
        var result: [String: Any] = ["scene": seq == 1 ? "loading" : "house", "heroReady": true, "heroId": "hero-\(seq)",
                                     "status": seq == 1 ? "waiting" : "ready"]
        if seq > 1 {
            result["features"] = ["moneyNoDecrease": true, "gameSpeed": 9] as [String: Any]
        }
        if clockScenario || clockExit || disconnectScenario || commandWrongID {
            var features = HadesPreferences.residentFeatures(HadesPreferences.defaults)
            features["invincibility"] = invincible
            result = ["scene": "house", "heroReady": true, "heroId": "hero", "status": "ready",
                      "features": features, "activeFeatures": Dictionary(uniqueKeysWithValues: HadesPreferences.metricGates.map { ($0, false) }),
                      "boonRarityTarget": "Heroic", "boonForceLegendary": false,
                      "boonForceDuo": false, "healthLocked": false, "moneyLocked": false,
                      "rerollsLocked": false, "resourceLocks": [String: Int]()]
        }
        if method == "configure", let configuredFeatures {
            result["features"] = configuredFeatures
            result["activeFeatures"] = Dictionary(uniqueKeysWithValues: HadesPreferences.metricGates.map { ($0, false) })
            result["boonRarityTarget"] = "Heroic"
            result["boonForceLegendary"] = false
            result["boonForceDuo"] = false
            result["healthLocked"] = false
            result["moneyLocked"] = false
            result["rerollsLocked"] = false
            result["resourceLocks"] = [String: Int]()
        }
        if home.lastPathComponent.hasPrefix("disconnect-stale-") {
            result["runtimeRevision"] = "fixture-gameplay-42"
        }
        if metricScenario {
            let ready = seq > 1
            let features = configuredFeatures ?? HadesPreferences.residentFeatures(HadesPreferences.defaults)
            result = ["scene": ready ? "run" : "loading", "heroReady": ready,
                      "heroId": ready ? "first-Hero" : "", "status": ready ? "ready" : "waiting",
                      "features": features, "activeFeatures": Dictionary(uniqueKeysWithValues: HadesPreferences.metricGates.map { ($0, false) }),
                      "boonRarityTarget": "Heroic", "boonForceLegendary": false, "boonForceDuo": false,
                      "healthLocked": false, "moneyLocked": false, "rerollsLocked": false,
                      "resourceLocks": [String: Int](), "metricGeneration": "resident-A"]
            if ready {
                result["metricContext"] = "save-A/run-A"
                result["metricOwner"] = seq == 2 ? "same-Hero/map-A" : "same-Hero/map-B"
                result["health"] = 30
                result["maxHealth"] = 50
                result["money"] = 100
                result["rerolls"] = 3
            }
        }
        let recovering = home.lastPathComponent.hasPrefix("lock-recovery-")
        if recovering {
            // Stay in loading: the live edit is present on the first rejoin,
            // then the next status observes convergence with the old document.
            let locked = [2, 3, 6].contains(seq)
            result = ["scene": "loading", "heroReady": false, "heroId": "", "status": "waiting",
                      "resourcesReady": true, "resources": ["Gems": 3], "resourceOwnerToken": "fixture/save-A",
                      "healthLocked": false, "moneyLocked": false, "rerollsLocked": false,
                      "resourceLocks": locked ? ["Gems": 3] : [String: Int]()]
        }
        let receiptID = (commandWrongID && method == "set_feature") ? "other" : id
        let row: [String: Any] = ["__mgtReceipt": ["id": receiptID, "method": method], "result": result]
        return .init(bytes: try JSONSerialization.data(withJSONObject: row), sequence: UInt64(seq)) {
            let path = self.home.appendingPathComponent("Library/Application Support/MacGamingTrainer/hades/runtime-request.json")
            let document = try BackendFiles.json(Data(contentsOf: path))
            let record = (document["requests"] as! [[String: Any]]).last!
            let receipt = record["receipt"] as? [String: Any]
            precondition(record["outcome"] as? String == "confirmed" && receipt?["ackId"] as? String == id)
            if method == "spawn_reward" && self.home.lastPathComponent == "clock-exit-confirmed" {
                throw POSIXError(.ETIMEDOUT)
            }
            if recovering {
                let lock = path.deletingLastPathComponent().appendingPathComponent("preferences.json.lock")
                if seq == 2 {
                    // Keep the old, readable file intact but make the next save fail.
                    try FileManager.default.removeItem(at: lock)
                    try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)
                } else if seq == 3 {
                    try FileManager.default.removeItem(at: lock)
                }
                try HadesWorkerRuntime.record("ack")
                return
            }
            if seq == 2 && self.home.lastPathComponent == "handoff" {
                // Another lease now owns a new, unconfirmed request with the
                // same method and target. This ACK still belongs to the old one.
                let replacement: [String: Any] = ["pid": document["pid"]!, "identity": document["identity"]!,
                                                  "method": record["method"]!]
                let data = try JSONSerialization.data(withJSONObject: replacement, options: [.sortedKeys])
                try data.write(to: path.appendingPathExtension("next"))
                try data.write(to: path, options: .atomic)
            } else if seq == 2 && !self.disconnectScenario && (!self.clockExit || self.home.lastPathComponent.hasPrefix("clock-exit-replaced-")) {
                // The Host may install this same-owner marker after this ACK.
                let unknown: [String: Any] = ["pid": self.owner.pid, "identity": self.owner.identity as Any, "method": "set_value"]
                let replacement = self.home.lastPathComponent == "clock-exit-replaced-confirmed" ? document : unknown
                try JSONSerialization.data(withJSONObject: replacement).write(to: path.appendingPathExtension("next"))
            }
            if seq == 6 && !self.clockScenario && !self.clockExit && !self.disconnectScenario { throw POSIXError(.ETIMEDOUT) }
            try HadesWorkerRuntime.record("ack")
        }
    }

    func currentSpeed(journal: RuntimeRecoveryJournal, deadline: ContinuousClock.Instant) throws -> Double? {
        guard clockScenario || clockExit || disconnectScenario else { return nil }
        try HadesWorkerRuntime.record("sample")
        if clockExit || disconnectScenario { return speed }
        switch HadesWorkerRuntime.trace.filter({ $0 == "sample" }).count {
        case 3, 4: throw WorkerFailure("time_warp_verify_failed", "host.timeWarp.error.verifyFailed")
        case 6, 8: return nil
        default: return 2.5
        }
    }

    func send(_ id: String, method: String, values: [String: Any],
              deadline: ContinuousClock.Instant) throws -> HadesColdConnect.Receipt {
        if method == "disable_all" {
            try HadesWorkerRuntime.record(method)
            let path = home.appendingPathComponent("Library/Application Support/MacGamingTrainer/hades/runtime-request.json")
            let preferences = path.deletingLastPathComponent().appendingPathComponent("preferences.json")
            if disconnectScenario {
                try Data(contentsOf: preferences).write(to: home.appendingPathComponent("before-disconnect.json"))
                if home.lastPathComponent == "disconnect-lost" { throw POSIXError(.ETIMEDOUT) }
            }
            invincible = false
            let result: [String: Any] = [
                "scene": "loading", "heroReady": false, "heroId": "", "status": "waiting",
                "features": HadesPreferences.residentFeatures(HadesPreferences.defaults),
                "activeFeatures": Dictionary(uniqueKeysWithValues:
                    HadesPreferences.residentFeatures(HadesPreferences.defaults).keys.map { ($0, false) }),
                "invincible": false, "boonRarityTarget": "Heroic", "boonForceLegendary": false, "boonForceDuo": false,
                "healthLocked": false, "moneyLocked": false, "rerollsLocked": false,
                "resourceLocks": [String: Int](),
            ]
            let receiptID = home.lastPathComponent == "disconnect-wrong-id" ? "other" : id
            let row: [String: Any] = ["__mgtReceipt": ["id": receiptID, "method": method], "result": result]
            return .init(bytes: try JSONSerialization.data(withJSONObject: row), sequence: 100) {
                let document = try BackendFiles.json(Data(contentsOf: path))
                let record = (document["requests"] as! [[String: Any]]).last!
                precondition(record["outcome"] as? String == "confirmed")
                if self.home.lastPathComponent == "disconnect-lost-ack" { throw POSIXError(.ETIMEDOUT) }
                try HadesWorkerRuntime.record("disable-ack")
            }
        }
        if disconnectScenario, method == "configure", let features = values["features"] as? [String: Any] {
            invincible = features["invincibility"] as? Bool == true
            return try receive(id, method, deadline)
        }
        if home.lastPathComponent.hasPrefix("disconnect-stale-"), method == "spawn_reward" {
            try HadesWorkerRuntime.record("stale-room")
            throw HadesColdConnect.Refusal(id: id, reason: .staleRoom)
        }
        if clockExit, method == "spawn_reward" {
            return try receive(id, method, deadline)
        }
        if clockScenario || commandWrongID, method == "set_feature", values["feature"] as? String == "invincibility",
           let value = values["value"] as? Bool {
            invincible = value
            return try receive(id, method, deadline)
        }
        if home.lastPathComponent.hasPrefix("lock-recovery-"), method == "lock_resource" {
            return try receive(id, method, deadline)
        }
        throw HadesColdConnect.Refusal(id: id, reason: .invalidValue)
    }

    func setSpeed(_ value: Double, journal: RuntimeRecoveryJournal, deadline: ContinuousClock.Instant) throws -> Double {
        if disconnectScenario {
            speed = value
            try HadesWorkerRuntime.record("speed:\(value)")
            return value
        }
        if clockExit {
            if value != 1 && home.lastPathComponent == "clock-exit-refused" {
                try HadesWorkerRuntime.record("claim-refused")
                throw WorkerFailure("runtime_not_ready", "hades.error.runtimeNotReady")
            }
            if value == 1 && home.lastPathComponent == "clock-exit-interrupted" {
                // End only this disposable test worker before it confirms the reset.
                try HadesWorkerRuntime.record("interrupted")
                _exit(70)
            }
            if value == 1 && home.lastPathComponent == "clock-exit-failed" {
                try HadesWorkerRuntime.record("reset-refused")
                throw WorkerFailure("time_warp_verify_failed", "host.timeWarp.error.verifyFailed")
            }
            if home.lastPathComponent == "clock-exit-adjusted" {
                // A valid readback reports the actual coefficient even when it
                // differs from the requested one; no transport is left pending.
                speed = value == 1 ? 1.25 : 2
                try HadesWorkerRuntime.record("adjusted:\(speed)")
                return speed
            }
            speed = value
            try HadesWorkerRuntime.record("speed:\(speed)")
            return speed
        }
        if clockScenario {
            if value == 1 {
                try HadesWorkerRuntime.record("reset")
                return 1
            }
            if value == 2.5 {
                try HadesWorkerRuntime.record("write")
                return value
            }
            throw WorkerFailure("time_warp_verify_failed", "host.timeWarp.error.verifyFailed")
        }
        throw WorkerFailure("runtime_not_ready", "hades.error.runtimeNotReady")
    }

    func close() throws { try HadesWorkerRuntime.record("close") }
}
