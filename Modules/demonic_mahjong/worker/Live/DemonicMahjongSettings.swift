import Foundation

/// Reusable preferences are separate from native readbacks and owner-bound
/// value locks, challenge caps, one-shot arrangements and physical edits.
/// This value never stores a save, run, slot, catalog generation or owner ID.
struct DemonicMahjongSettings: Equatable {
    enum Key: String, CaseIterable, Codable {
        case speedPoints, infiniteHealth, infiniteSoul, infiniteGold, infiniteDraws, infiniteWinSlots, keepOfferings
        case freeMetaPurchases, infiniteAltarRerolls, opponentNoScore
        case coinMultiplierPoints, finalScorePoints, ordinaryScorePoints, independentScorePoints

        var boolean: Bool {
            switch self {
            case .speedPoints, .coinMultiplierPoints, .finalScorePoints, .ordinaryScorePoints, .independentScorePoints: false
            default: true
            }
        }
        var neutral: Int { boolean ? 0 : 100 }
        var control: String {
            switch self {
            case .speedPoints: "gameSpeed"
            case .coinMultiplierPoints: "coinMultiplier"
            case .finalScorePoints: "finalScoreMultiplier"
            case .ordinaryScorePoints: "scoreMultiplier"
            case .independentScorePoints: "independentMultiplier"
            default: rawValue
            }
        }
        func valid(_ value: Int) -> Bool {
            switch self {
            case .speedPoints: (25...300).contains(value)
            case .coinMultiplierPoints: (50...500).contains(value)
            case .finalScorePoints, .ordinaryScorePoints, .independentScorePoints: (0...1000).contains(value)
            default: (0...1).contains(value)
            }
        }
        var vital: DemonicMahjongGuards.Kind? {
            switch self { case .infiniteHealth: .health; case .infiniteSoul: .soul; default: nil }
        }
        var countGuard: DemonicMahjongCountGuards.Kind? {
            switch self { case .infiniteDraws: .draws; case .infiniteWinSlots: .wins; default: nil }
        }
        var scoped: DemonicMahjongScopedToggle.Kind? {
            switch self {
            case .infiniteGold: .infiniteGold
            case .keepOfferings: .keepOfferings
            case .freeMetaPurchases: .freeMeta
            case .infiniteAltarRerolls: .altarGuard
            default: nil
            }
        }
        var score: DemonicMahjongScoreEffects.Kind? {
            switch self {
            case .opponentNoScore: .opponent
            case .finalScorePoints: .final
            case .ordinaryScorePoints: .ordinary
            case .independentScorePoints: .independent
            default: nil
            }
        }
        // Even an inconsistent optional owner can report a non-neutral
        // configured effect. It is not authority to write, but it must not
        // be mistaken for positive proof that a requested release is done.
        fileprivate func reportedPoints(_ status: DemonicMahjongNativeStatus) -> Int? {
            if let vital { return vital.enabled(status).map { $0 ? 1 : 0 } }
            if let countGuard { return countGuard.enabled(status).map { $0 ? 1 : 0 } }
            if let scoped { return scoped.enabled(status).map { $0 ? 1 : 0 } }
            if let score { return score.points(status) }
            if self == .coinMultiplierPoints { return status.goldMultiplierPoints }
            return status.speed.flatMap { Int(exactly: ($0 * 100).rounded()) }
        }
        fileprivate func nativePoints(_ status: DemonicMahjongNativeStatus) -> Int? {
            if let vital { return vital.consistent(status) ? vital.enabled(status).map { $0 ? 1 : 0 } : nil }
            if let countGuard { return countGuard.consistent(status) ? countGuard.enabled(status).map { $0 ? 1 : 0 } : nil }
            if let scoped { return scoped.consistent(status) ? scoped.enabled(status).map { $0 ? 1 : 0 } : nil }
            if let score { return score.consistent(status) ? score.points(status) : nil }
            if self == .coinMultiplierPoints { return DemonicMahjongGoldMultiplier.consistent(status) ? status.goldMultiplierPoints : nil }
            guard let speed = status.speed, let points = Int(exactly:(speed * 100).rounded()),
                  valid(points), Double(points) / 100 == speed else { return nil }
            return points
        }
        func observedActive(_ status: DemonicMahjongNativeStatus) -> Bool? {
            if let vital { return vital.active(status) }
            if let countGuard { return countGuard.active(status) }
            if let scoped { return scoped.active(status) }
            if let score { return score.active(status) }
            if self == .coinMultiplierPoints { return status.goldMultiplierActive }
            return status.speedAvailable == true ? status.speed.map { $0 != 1 } : nil
        }
    }

    struct Delta: Equatable, Codable {
        let key: Key
        let points: Int
        var fields: BackendFields { [key.rawValue: key.boolean ? .bool(points == 1) : .integer(Int64(points))] }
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

    private static let v1TwelveKeys: Set<String> = [
        "speedPoints", "infiniteHealth", "infiniteSoul", "infiniteGold", "keepOfferings",
        "freeMetaPurchases", "infiniteAltarRerolls", "opponentNoScore",
        "coinMultiplierPoints", "finalScorePoints", "ordinaryScorePoints", "independentScorePoints"
    ]

    /// Earlier development presets contained only speed or the first twelve
    /// reusable settings; migrate both cleanly while refusing arbitrary subsets.
    init(fields: BackendFields) throws {
        let keys = Set(fields.keys)
        guard keys == ["speedPoints"] || keys == Self.v1TwelveKeys || keys == Set(Key.allCases.map(\.rawValue)) else {
            throw WorkerFailure.invalid("Invalid restored trainer settings.")
        }
        for key in Key.allCases where fields[key.rawValue] != nil {
            let points: Int?
            if key.boolean {
                if case .bool(let enabled) = fields[key.rawValue] { points = enabled ? 1 : 0 } else { points = nil }
            } else {
                points = fields[key.rawValue]?.number.flatMap(Int.init(exactly:))
            }
            guard let points, key.valid(points) else { throw WorkerFailure.invalid("Invalid restored trainer setting.") }
            if points != key.neutral { values[key] = points }
        }
    }

    func applying(_ delta: Delta) -> Self {
        precondition(delta.key.valid(delta.points))
        var result = self
        result.values[delta.key] = delta.points == delta.key.neutral ? nil : delta.points
        return result
    }

    /// Only a reusable setting command yields a delta. Existing bound requests
    /// still use their original exact owner when sent; a stale binding must not
    /// be silently replaced with a fresh owner by this function.
    static func delta(command: String, fields: BackendFields) throws -> Delta? {
        let key: Key, ownerKey: String?, selector: String?
        switch command {
        case "set_game_speed":
            return .init(key:.speedPoints, points:try DemonicMahjongSpeed.Request(fields).points)
        case "set_match_guard":
            guard case .string(let vital) = fields["vital"], let kind = DemonicMahjongGuards.Kind(rawValue:vital),
                  let found = Key.allCases.first(where: { $0.vital == kind }) else { throw WorkerFailure.invalid("Invalid resource guard.") }
            key = found; ownerKey = "guardOwner"; selector = "vital"
        case "set_match_count_guard":
            guard case .string(let counter) = fields["counter"], let kind = DemonicMahjongCountGuards.Kind(rawValue: counter),
                  let found = Key.allCases.first(where: { $0.countGuard == kind }) else { throw WorkerFailure.invalid("Invalid match counter guard.") }
            key = found; ownerKey = "countGuardOwner"; selector = "counter"
        case "keep_offerings", "free_meta", "gold_guard", "altar_guard":
            guard let kind = DemonicMahjongScopedToggle.Kind(rawValue:command),
                  let found = Key.allCases.first(where: { $0.scoped == kind }) else { return nil }
            key = found; ownerKey = kind.bindingKey; selector = nil
        case "gold_multiplier":
            key = .coinMultiplierPoints; ownerKey = "goldMultiplierOwner"; selector = nil
        case "set_score_preference":
            guard case .string(let effect) = fields["effect"], let kind = DemonicMahjongScoreEffects.Kind(rawValue:effect),
                  let found = Key.allCases.first(where: { $0.score == kind }) else {
                throw WorkerFailure.invalid("Invalid reusable score preference.")
            }
            key = found; ownerKey = "scoreEffectOwner"; selector = "effect"
        default: return nil
        }
        let valueKey = command == "set_match_count_guard" ? "locked" : (key.boolean ? "enabled" : "value")
        var expected: Set<String> = [valueKey]
        if let selector { expected.insert(selector) }
        if let ownerKey, fields[ownerKey] != nil {
            expected.insert(ownerKey)
            guard case .string(let owner) = fields[ownerKey], DemonicMahjongMatch.validOwner(owner) else {
                throw WorkerFailure.invalid("Invalid setting owner.")
            }
        }
        guard Set(fields.keys) == expected else { throw WorkerFailure.invalid("Invalid trainer setting.") }
        let points: Int
        if key.boolean {
            guard case .bool(let enabled) = fields[valueKey] else { throw WorkerFailure.invalid("Invalid switch value.") }
            points = enabled ? 1 : 0
        } else {
            guard let raw = fields[valueKey]?.number, let exact = Int(exactly:(raw * 100).rounded()),
                  Double(exact) / 100 == raw else { throw WorkerFailure.invalid("Invalid multiplier.") }
            points = exact
        }
        guard key.valid(points) else { throw WorkerFailure.invalid("Invalid trainer setting.") }
        return .init(key:key, points:points)
    }

    /// Called only after the journal has settled an exact retained native
    /// receipt. Its validated packet identifies the reusable preference, not
    /// any historical owner to reuse. Owner-specific effects return nil.
    static func recoveryDelta(mutation: DemonicMahjongMutation) -> Delta? {
        let parts = String(decoding:mutation.packet,as:UTF8.self).split(separator:":",omittingEmptySubsequences:false).map(String.init)
        guard let last = parts.last, let points = Int(last), String(points) == last else { return nil }
        let key: Key?
        switch mutation.method {
        case "set_game_speed":
            key = parts.count == 2 && parts[0] == "speed" ? .speedPoints : nil
        case "set_match_guard":
            key = parts.count == 4 && parts[0] == "match_guard" ?
                Key.allCases.first { $0.vital?.rawValue == parts[2] } : nil
        case "set_match_count_guard":
            key = parts.count == 4 && parts[0] == "match_count_guard" ?
                Key.allCases.first { $0.countGuard?.rawValue == parts[2] } : nil
        case "keep_offerings", "free_meta", "gold_guard", "altar_guard":
            key = parts.count == 3 && parts[0] == mutation.method ?
                Key.allCases.first { $0.scoped?.rawValue == parts[0] } : nil
        case "set_score_effect":
            key = parts.count == 4 && parts[0] == "score_effect" ?
                Key.allCases.first { $0.score?.rawValue == parts[2] } : nil
        case "gold_multiplier":
            key = parts.count == 3 && parts[0] == "gold_multiplier" ? .coinMultiplierPoints : nil
        default: return nil
        }
        guard let key, key.valid(points) else { return nil }
        return .init(key:key,points:points)
    }

    /// Fresh, exact action admission for restoring a previously accepted
    /// preference. Never stages a value lock, one-shot or challenge cap.
    static func restorationMutation(_ delta: Delta, status: DemonicMahjongNativeStatus) throws -> DemonicMahjongMutation? {
        let key = delta.key, points = delta.points, neutral = points == key.neutral
        guard key.valid(points), status.runtimeReady else { return nil }
        let releaseOwner = String(repeating:"0",count:32)
        let mutation: DemonicMahjongMutation
        if let vital = key.vital {
            let owner = neutral ? releaseOwner : vital.owner(status)
            guard vital.consistent(status),let owner,neutral || owner != releaseOwner else { return nil }
            mutation = try DemonicMahjongGuards.Request(["vital":.string(vital.rawValue),"guardOwner":.string(owner),"enabled":.bool(!neutral)]).mutation()
        } else if let countGuard = key.countGuard {
            let owner = neutral ? releaseOwner : countGuard.owner(status)
            guard countGuard.consistent(status),let owner,neutral || owner != releaseOwner else { return nil }
            mutation = try DemonicMahjongCountGuards.Request(["counter":.string(countGuard.rawValue),"countGuardOwner":.string(owner),"locked":.bool(!neutral)]).mutation()
        } else if let kind = key.scoped {
            let owner = neutral ? releaseOwner : kind.owner(status)
            guard kind.consistent(status),let owner,neutral || owner != releaseOwner else { return nil }
            mutation = try DemonicMahjongScopedToggle.Request(kind:kind,params:[kind.bindingKey:.string(owner),"enabled":.bool(!neutral)]).mutation()
        } else if let kind = key.score {
            let owner = neutral ? releaseOwner : status.scoreEffectOwner
            guard kind.consistent(status),let owner,neutral || owner != releaseOwner else { return nil }
            let fields: BackendFields = ["effect":.string(kind.rawValue),"scoreEffectOwner":.string(owner),
                key.boolean ? "enabled" : "value":key.boolean ? .bool(!neutral) : BackendValue(number:Double(points)/100)]
            mutation = try DemonicMahjongScoreEffects.Request(fields).mutation()
        } else if key == .coinMultiplierPoints {
            let owner = neutral ? releaseOwner : status.goldMultiplierOwner
            guard DemonicMahjongGoldMultiplier.consistent(status),let owner,neutral || owner != releaseOwner else { return nil }
            mutation = try DemonicMahjongGoldMultiplier.Request(["goldMultiplierOwner":.string(owner),"value":BackendValue(number:Double(points)/100)]).mutation()
        } else {
            mutation = try DemonicMahjongSpeed.Request(points:points).mutation()
        }
        return mutation.admits(status) ? mutation : nil
    }

    private func satisfied(_ key: Key, status: DemonicMahjongNativeStatus) -> Bool {
        let desired = value(key), actual = key.nativePoints(status)
        if desired == key.neutral {
            let reported = key.reportedPoints(status)
            return (reported == nil || reported == desired) && key.observedActive(status) != true
        }
        return actual == desired && key.observedActive(status) == true
    }

    func isSatisfied(status: DemonicMahjongNativeStatus) -> Bool {
        Key.allCases.allSatisfy { satisfied($0,status:status) }
    }

    /// Ordered serial candidates only; re-evaluate against each fresh receipt
    /// before sending the next. A missing owner leaves preference pending.
    func restorationPlan(status: DemonicMahjongNativeStatus) throws -> [(Delta,DemonicMahjongMutation)] {
        try Key.allCases.compactMap { key in
            guard !satisfied(key,status:status) else { return nil }
            let delta = Delta(key:key,points:value(key))
            return try Self.restorationMutation(delta,status:status).map { (delta,$0) }
        }
    }

    /// The preference is a configured value, not proof of a native effect.
    /// A connected control retains an exact live binding and real readback
    /// when present; unavailable/independent settings have no native binding.
    func project(_ state: inout WorkbenchState, status: DemonicMahjongNativeStatus?, writable: Bool) {
        for key in Key.allCases {
            let desired = value(key), controlID = key.control
            var control = state.controls[controlID] ?? .init()
            let previousReading = control.readback?.value
            let actualEffect = control.active
            control.value = key.boolean ? .bool(desired == 1) : BackendValue(number:Double(desired)/100)
            if key.boolean {
                control.active = state.connected && desired == 1 && actualEffect == true ? true :
                    state.connected && desired == 0 && actualEffect == false ? false : nil
                control.dormant = desired == 1 && control.active != true
            } else if !state.connected {
                control.readback = .init(kind: .setting)
            } else {
                let effective = previousReading
                control.readback = .init(kind: .configured, value: effective)
                if key == .speedPoints, effective == control.value {
                    control.readback = .init(kind:.coefficient,value:effective)
                }
            }
            // A detached/temporarily ownerless preference edit is independent;
            // exact live admission remains in the original provider binding.
            if !state.connected || control.binding == nil {
                control.binding = nil
                control.issue = nil
            } else if !writable {
                // No new native authority while the route is held.
                control.binding = nil
            }
            state.controls[controlID] = control
        }
    }
}
