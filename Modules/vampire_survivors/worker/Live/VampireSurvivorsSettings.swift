import Foundation

/// Reusable Vampire Survivors preferences (toggles, multipliers, and Game Speed).
/// Never stores save-specific values, run owners, equipped items, or one-shot actions.
struct VampireSurvivorsSettings: Equatable {
    enum Key: String, CaseIterable, Codable {
        case speedPoints
        case invincibility, keepHealth, infiniteGold, noWeaponCooldown
        case oneHitKill, freezeEnemies, keepRevivals, freezeStageTimer
        case bestTreasure, quickTreasureAnim, keepRerolls, keepSkips, keepBanishes
        case ignoreWalls, preventWhiteHand, allowDuplicateWeapons, allowDuplicatePassives, unlimitedArcanas
        case damageMultiplierPoints, xpMultiplierPoints, coinMultiplierPoints
        case enemySpeedMultiplierPoints, stageTimerSpeedPoints

        var boolean: Bool {
            switch self {
            case .speedPoints, .damageMultiplierPoints, .xpMultiplierPoints,
                 .coinMultiplierPoints, .enemySpeedMultiplierPoints, .stageTimerSpeedPoints:
                return false
            default:
                return true
            }
        }

        var neutral: Int { boolean ? 0 : 100 }

        var controlID: String {
            switch self {
            case .speedPoints: "gameSpeed"
            case .damageMultiplierPoints: "damageMultiplier"
            case .xpMultiplierPoints: "xpMultiplier"
            case .coinMultiplierPoints: "coinMultiplier"
            case .enemySpeedMultiplierPoints: "enemySpeedMultiplier"
            case .stageTimerSpeedPoints: "stageTimerSpeed"
            default: rawValue
            }
        }

        var nativeKey: String { controlID }

        var bounds: ClosedRange<Int> {
            switch self {
            case .speedPoints: 10...500
            case .damageMultiplierPoints, .xpMultiplierPoints, .coinMultiplierPoints: 10...10000
            case .enemySpeedMultiplierPoints: 0...500
            case .stageTimerSpeedPoints: 0...1000
            default: 0...1
            }
        }

        func valid(_ value: Int) -> Bool { bounds.contains(value) }

        func observedPoints(_ status: VampireSurvivorsNativeStatus) -> Int? {
            if self == .speedPoints {
                guard let speed = status.speed, speed.isFinite,
                      let pts = Int(exactly: (speed * 100).rounded()),
                      valid(pts), abs(Double(pts) / 100.0 - speed) < 1e-6 else { return nil }
                return pts
            }
            if boolean {
                return status.toggles?[nativeKey].map { $0 ? 1 : 0 }
            }
            return status.multipliers?[nativeKey]
        }

        func observedActive(_ status: VampireSurvivorsNativeStatus) -> Bool? {
            if self == .speedPoints {
                return status.speedAvailable == true ? status.speed.map { abs($0 - 1.0) > 1e-6 } : nil
            }
            if boolean {
                return status.toggles?[nativeKey]
            }
            return status.multipliers?[nativeKey].map { $0 != 100 }
        }
    }

    struct Delta: Equatable, Codable {
        let key: Key
        let points: Int
    }

    private var values: [Key: Int] = [:]

    init() {}

    var speedPoints: Int { value(.speedPoints) }

    func value(_ key: Key) -> Int { values[key] ?? key.neutral }

    var fields: BackendFields {
        Dictionary(uniqueKeysWithValues: Key.allCases.map {
            ($0.rawValue, $0.boolean ? .bool(value($0) == 1) : .integer(Int64(value($0))))
        })
    }

    init(fields: BackendFields) throws {
        let keys = Set(fields.keys)
        let expected = Set(Key.allCases.map(\.rawValue))
        guard keys == ["speedPoints"] || keys == expected else {
            throw WorkerFailure.invalid("Invalid restored Vampire Survivors settings.")
        }
        for key in Key.allCases where fields[key.rawValue] != nil {
            let pts: Int?
            if key.boolean {
                if case .bool(let flag) = fields[key.rawValue] { pts = flag ? 1 : 0 } else { pts = nil }
            } else {
                pts = fields[key.rawValue]?.number.flatMap(Int.init(exactly:))
            }
            guard let pts, key.valid(pts) else {
                throw WorkerFailure.invalid("Invalid restored setting value for \(key.rawValue).")
            }
            if pts != key.neutral { values[key] = pts }
        }
    }

    func applying(_ delta: Delta) -> Self {
        precondition(delta.key.valid(delta.points))
        var copy = self
        copy.values[delta.key] = delta.points == delta.key.neutral ? nil : delta.points
        return copy
    }

    static func parsePercentPoints(_ raw: BackendValue?, in bounds: ClosedRange<Int>) throws -> Int {
        guard let n = raw?.number, n.isFinite else {
            throw WorkerFailure.invalid("Expected a finite numeric multiplier.")
        }
        let scaled = n * 100.0
        let rounded = scaled.rounded()
        guard abs(scaled - rounded) < 1e-6, let pts = Int(exactly: rounded),
              bounds.contains(pts), abs(Double(pts) / 100.0 - n) < 1e-6 else {
            throw WorkerFailure.invalid("Multiplier is outside allowed range or precision.")
        }
        return pts
    }

    static func delta(command: String, fields: BackendFields) throws -> Delta? {
        switch command {
        case "set_game_speed":
            guard Set(fields.keys) == ["value"] else {
                throw WorkerFailure.invalid("Invalid game speed parameters.")
            }
            let pts = try parsePercentPoints(fields["value"], in: Key.speedPoints.bounds)
            return Delta(key: .speedPoints, points: pts)
        case "set_toggle":
            guard Set(fields.keys) == ["feature", "value"],
                  case .string(let name) = fields["feature"],
                  case .bool(let flag) = fields["value"],
                  let key = Key(rawValue: name), key.boolean else {
                throw WorkerFailure.invalid("Invalid toggle parameters.")
            }
            return Delta(key: key, points: flag ? 1 : 0)
        case "set_multiplier":
            guard Set(fields.keys) == ["multiplier", "value"],
                  case .string(let name) = fields["multiplier"],
                  let key = Key.allCases.first(where: { !$0.boolean && $0 != .speedPoints && $0.controlID == name }) else {
                throw WorkerFailure.invalid("Invalid multiplier parameters.")
            }
            let pts = try parsePercentPoints(fields["value"], in: key.bounds)
            return Delta(key: key, points: pts)
        default:
            return nil
        }
    }

    static func nativeMutation(for delta: Delta) throws -> VampireSurvivorsMutation {
        let key = delta.key, pts = delta.points
        let packet: String
        let method: String
        if key == .speedPoints {
            method = "set_game_speed"
            packet = "speed:\(pts)"
        } else if key.boolean {
            method = "set_toggle"
            packet = "toggle:\(key.nativeKey):\(pts)"
        } else {
            method = "set_multiplier"
            packet = "multiplier:\(key.nativeKey):\(pts)"
        }
        let context = try JSONEncoder().encode(delta)
        return VampireSurvivorsMutation(
            method: method,
            packet: Data(packet.utf8),
            proofContext: context,
            definiteRefusals: [
                -20: WorkerFailure("not_ready", key == .speedPoints
                    ? "vampireSurvivors.issue.speedUnavailable"
                    : "host.backend.error.operationFailed"),
            ],
            admits: { status in
                guard status.runtimeReady, status.isOnline != true else { return false }
                if key == .speedPoints {
                    return status.speedAvailable == true && (pts == 100 || status.speed != nil)
                }
                return true
            },
            decode: { data in
                guard let receipt = try? JSONDecoder().decode(VampireSurvivorsNativeReceipt.self, from: data),
                      receipt.confirmed, let status = receipt.status, status.consistent, status.runtimeReady,
                      key.observedPoints(status) == pts else { return nil }
                return .init(status: status, proof: [
                    "method": method, "control": key.controlID, "points": pts,
                ])
            },
            persistentSpeedTarget: key == .speedPoints ? pts : nil
        )
    }

    static func recoveryMutation(method: String, context: Data) -> VampireSurvivorsMutation? {
        guard ["set_game_speed", "set_toggle", "set_multiplier"].contains(method),
              let delta = try? JSONDecoder().decode(Delta.self, from: context),
              delta.key.valid(delta.points) else { return nil }
        return try? nativeMutation(for: delta)
    }

    private func satisfied(_ key: Key, status: VampireSurvivorsNativeStatus) -> Bool {
        let desired = value(key)
        guard let actual = key.observedPoints(status) else { return desired == key.neutral }
        return actual == desired
    }

    func isSatisfied(status: VampireSurvivorsNativeStatus) -> Bool {
        Key.allCases.allSatisfy { satisfied($0, status: status) }
    }

    func restorationPlan(status: VampireSurvivorsNativeStatus) throws -> [(Delta, VampireSurvivorsMutation)] {
        guard status.runtimeReady, status.isOnline != true else { return [] }
        return try Key.allCases.compactMap { key in
            guard !satisfied(key, status: status) else { return nil }
            let delta = Delta(key: key, points: value(key))
            let mutation = try Self.nativeMutation(for: delta)
            return mutation.admits(status) ? (delta, mutation) : nil
        }
    }

    func project(_ state: inout WorkbenchState, status: VampireSurvivorsNativeStatus?, writable: Bool) {
        let onlineBlocked = status?.isOnline == true
        for key in Key.allCases {
            let desired = value(key)
            let id = key.controlID
            var control = state.controls[id] ?? .init()
            control.value = key.boolean ? .bool(desired == 1) : BackendValue(number: Double(desired) / 100.0)
            if onlineBlocked {
                control.issue = .init("vampireSurvivors.issue.onlineDisabled")
                control.active = false
            } else if key.boolean {
                if state.connected, let status {
                    let live = key.observedActive(status) == true
                    control.active = (desired == 1 && live) ? true : (desired == 0 && !live ? false : nil)
                    control.dormant = desired == 1 && !live
                } else {
                    control.active = nil
                    control.dormant = desired == 1
                }
                control.issue = (state.connected && !writable) ? .init("host.backend.error.operationFailed") : nil
            } else if !state.connected {
                control.readback = .init(kind: .setting)
                control.issue = nil
            } else if let status {
                if key == .speedPoints {
                    let liveSpeed = status.speed.flatMap { $0.isFinite ? BackendValue(number: $0) : nil }
                    if status.speedAvailable == true, let liveSpeed {
                        let same = abs((liveSpeed.number ?? 0) - Double(desired) / 100.0) < 1e-6
                        control.readback = same ? .init(kind: .coefficient) : .init(kind: .configured, value: liveSpeed)
                        control.issue = writable ? nil : .init("vampireSurvivors.issue.speedUnavailable")
                    } else {
                        control.readback = .init(kind: .unavailable)
                        control.issue = .init("vampireSurvivors.issue.speedUnavailable")
                    }
                } else {
                    let liveVal = key.observedPoints(status).map { BackendValue(number: Double($0) / 100.0) }
                    control.readback = .init(kind: .configured, value: liveVal)
                    control.issue = writable ? nil : .init("host.backend.error.operationFailed")
                }
            }
            state.controls[id] = control
        }
    }
}
