import Foundation

/// Reusable switches, multipliers and Game Speed. Values and actions that
/// belong to one run or save are never kept here.
struct VampireSurvivorsSettings: Equatable {
    enum Key: String, CaseIterable, Codable {
        case speedPoints
        case invincibility, keepHealth, infiniteGold, noWeaponCooldown
        case oneHitKill, freezeEnemies, keepRevivals, freezeStageTimer
        case bestTreasure, quickTreasureAnim, keepRerolls, keepSkips, keepBanishes
        case preventWhiteHand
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

        /// What the game library holds, whether or not it can act now.
        func observedPoints(_ status: VampireSurvivorsNativeStatus) -> Int? {
            if self == .speedPoints {
                guard let speed = status.speed, let points = Int(exactly: (speed * 100).rounded()),
                      valid(points) else { return nil }
                return points
            }
            return boolean ? status.toggles[controlID].map { $0 ? 1 : 0 } : status.multipliers[controlID]
        }

        /// What the game runs with. Held effects rest during online play.
        func effectivePoints(_ status: VampireSurvivorsNativeStatus) -> Int? {
            self == .speedPoints || status.offlinePlay ? observedPoints(status) : neutral
        }

        func admits(_ points: Int, _ status: VampireSurvivorsNativeStatus) -> Bool {
            status.runtimeReady && (points == neutral || status.offlinePlay)
                && (self != .speedPoints || status.speedAvailable)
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

    /// Every setting by its stable name, as a request keeps it.
    var points: [String: Int] { Dictionary(uniqueKeysWithValues: Key.allCases.map { ($0.rawValue, value($0)) }) }

    var fields: BackendFields {
        Dictionary(uniqueKeysWithValues: Key.allCases.map {
            ($0.rawValue, $0.boolean ? .bool(value($0) == 1) : .integer(Int64(value($0))))
        })
    }

    init(fields: BackendFields) throws {
        guard Set(fields.keys) == Set(Key.allCases.map(\.rawValue)) else {
            throw WorkerFailure.invalid("Invalid restored Vampire Survivors settings.")
        }
        for key in Key.allCases {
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

    private func satisfied(_ key: Key, status: VampireSurvivorsNativeStatus) -> Bool {
        guard let actual = key.observedPoints(status) else { return value(key) == key.neutral }
        return actual == value(key)
    }

    func isSatisfied(status: VampireSurvivorsNativeStatus) -> Bool {
        Key.allCases.allSatisfy { satisfied($0, status: status) }
    }

    /// The settings that differ from the game and can be applied to it now.
    func restorationPlan(status: VampireSurvivorsNativeStatus) -> [Delta] {
        Key.allCases.filter { !satisfied($0, status: status) && $0.admits(value($0), status) }
            .map { Delta(key: $0, points: value($0)) }
    }

    /// A setting stays editable whatever the game is doing. The reading beside
    /// it tells whether the game runs with it.
    func project(_ state: inout WorkbenchState, status: VampireSurvivorsNativeStatus?) {
        for key in Key.allCases {
            let desired = value(key)
            let live = state.connected ? status.flatMap { key.effectivePoints($0) } : nil
            var control = WorkbenchState.Control()
            if key.boolean {
                control.value = .bool(desired == 1)
                control.active = live == desired ? desired == 1 : nil
                control.dormant = desired == 1 && live != 1
            } else {
                control.value = BackendValue(number: Double(desired) / 100)
                let reading = live.map { BackendValue(number: Double($0) / 100) }
                if !state.connected {
                    control.readback = .init(kind: .setting)
                } else if key == .speedPoints, live == nil || live == desired {
                    control.readback = .init(kind: live == nil ? .unavailable : .coefficient)
                } else {
                    control.readback = .init(kind: .configured, value: reading)
                }
            }
            state.controls[key.controlID] = control
        }
    }
}
