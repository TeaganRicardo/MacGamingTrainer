import Foundation

enum DemonicMahjongMatch {
    struct Status: Decodable {
        let ownerObservation: DemonicMahjongNativeStatus.OwnerObservation
        let sceneInstance: Int32?
        let roundEnded: Bool?
        let canForceWin: Bool?
        let playerInstance: Int32?
        let statisticsInstance: Int32?
        let scoreboardInstance: Int32?
        let health: Int32?
        let maxHealth: Int32?
        let soul: Int32?
        let maxSoul: Int32?
        let turnCount: Int32?
        let openingSwapsLeft: Int32?
        let drawsLeft: Int32?
        let drawsTotal: Int32?
        let fetchNumber: Int32?
        let huSlotCursor: Int32?
        let drawOwner: String?
        let scoreOwner: String?
        let winOwner: String?
        let healthOwner: String?
        let soulOwner: String?
        let winSlots: Int32?
        let winsRemaining: Int32?
        // The installed game uses System.Decimal (96-bit), not Double.
        let playerScore: String?
        let opponentScore: String?
        let statisticsPlayerScore: String?
        let statisticsOpponentScore: String?

        var consistent: Bool {
            (ownerObservation == .present) == (sceneInstance != nil) &&
                (ownerObservation == .present) == (roundEnded != nil) &&
                (canForceWin != true || scoreOwner != nil && roundEnded == false) &&
                (drawOwner.map { validOwner($0) && ownerObservation == .present &&
                    roundEnded == false && playerInstance != nil && statisticsInstance != nil &&
                    drawsLeft != nil && drawsTotal != nil } ?? true) &&
                (scoreOwner.map { validOwner($0) && ownerObservation == .present &&
                    roundEnded == false && playerInstance != nil && statisticsInstance != nil &&
                    scoreboardInstance != nil && playerScore != nil && opponentScore != nil } ?? true) &&
                (winSlots == nil) == (winsRemaining == nil) &&
                (winSlots.map { total in
                    huSlotCursor.map { used in used >= 0 && total >= used && winsRemaining == total - used } ?? false
                } ?? true) &&
                (winOwner.map { validOwner($0) && ownerObservation == .present && roundEnded == false &&
                    playerInstance != nil && winSlots != nil && winsRemaining != nil } ?? true) &&
                (healthOwner.map { validOwner($0) && ownerObservation == .present && roundEnded == false &&
                    playerInstance != nil && health != nil && maxHealth != nil } ?? true) &&
                (soulOwner.map { validOwner($0) && ownerObservation == .present && roundEnded == false &&
                    playerInstance != nil && soul != nil && maxSoul != nil } ?? true)
        }
    }

    struct DrawRequest: Codable {
        let owner: String
        let value: Int32

        init(_ params: BackendFields) throws {
            guard Set(params.keys) == ["drawOwner", "value"],
                  case .string(let owner) = params["drawOwner"], validOwner(owner),
                  let raw = params["value"]?.number, let value = Int32(exactly: raw), value >= 0 else {
                throw WorkerFailure.invalid("Invalid remaining-draw edit.")
            }
            self.owner = owner
            self.value = value
        }

        var valid: Bool { validOwner(owner) && value >= 0 }
        private var packet: Data { Data("match_draws_left:\(owner):\(value)".utf8) }

        func admits(_ status: DemonicMahjongNativeStatus) -> Bool {
            guard status.runtimeReady, let match = status.match, match.consistent,
                  match.drawOwner == owner, match.roundEnded == false,
                  let current = match.drawsLeft, current >= 0 else { return false }
            return true
        }

        private struct NativeReceipt: Decodable {
            let command, owner: String
            let requested: Int32
            let actual: Int32?
            let status: DemonicMahjongNativeStatus
        }

        func decode(_ data: Data) -> DemonicMahjongMutation.Receipt? {
            guard let receipt = try? JSONDecoder().decode(NativeReceipt.self, from: data),
                  receipt.command == "match_draws_left", receipt.owner == owner,
                  receipt.requested == value, receipt.actual == value,
                  receipt.status.consistent, admits(receipt.status),
                  receipt.status.match?.drawsLeft == value else { return nil }
            return .init(status: receipt.status, proof: [
                "command": receipt.command, "owner": owner, "requested": value, "actual": value
            ])
        }

        func mutation() throws -> DemonicMahjongMutation {
            guard valid else { throw WorkerFailure.invalid("Invalid remaining-draw receipt identity.") }
            return .init(method: "set_draws_remaining", packet: packet,
                proofContext: try JSONEncoder().encode(self),
                definiteRefusals: [-20: WorkerFailure("stale_action", "demonicMahjong.issue.matchUnavailable")],
                admits: admits, decode: decode)
        }
    }

    struct WinRequest: Codable {
        let owner: String
        let value: Int32

        init(_ params: BackendFields) throws {
            guard Set(params.keys) == ["winOwner", "value"],
                  case .string(let owner) = params["winOwner"], validOwner(owner),
                  let raw = params["value"]?.number, let value = Int32(exactly: raw),
                  (0...99).contains(value) else { throw WorkerFailure.invalid("Invalid winning-slot capacity.") }
            self.owner = owner
            self.value = value
        }

        private func admits(_ status: DemonicMahjongNativeStatus) -> Bool {
            guard status.runtimeReady, let match = status.match, match.consistent,
                  match.winOwner == owner, match.roundEnded == false,
                  let used = match.huSlotCursor, value >= used else { return false }
            return true
        }

        private struct NativeReceipt: Decodable {
            let command, owner: String
            let requested: Int32
            let actual: Int32?
            let status: DemonicMahjongNativeStatus
        }

        private func decode(_ data: Data) -> DemonicMahjongMutation.Receipt? {
            guard let receipt = try? JSONDecoder().decode(NativeReceipt.self, from: data),
                  receipt.command == "match_win_slots", receipt.owner == owner,
                  receipt.requested == value, receipt.actual == value,
                  receipt.status.consistent, admits(receipt.status),
                  receipt.status.match?.winSlots == value else { return nil }
            return .init(status: receipt.status, proof: [
                "command": receipt.command, "owner": owner, "requested": value, "actual": value
            ])
        }

        func mutation() throws -> DemonicMahjongMutation {
            guard validOwner(owner), (0...99).contains(value) else {
                throw WorkerFailure.invalid("Invalid winning-slot receipt identity.")
            }
            return .init(method: "set_match_win_slots",
                packet: Data("match_win_slots:\(owner):\(value)".utf8),
                proofContext: try JSONEncoder().encode(self),
                definiteRefusals: [-20: WorkerFailure("stale_action", "demonicMahjong.issue.matchUnavailable")],
                admits: admits, decode: decode)
        }
    }

    struct MapVitals: Decodable {
        let health,maxHealth,soul,maxSoul:Int32?
        let healthOwner,soulOwner:String?
    }

    enum Vital: String, Codable, CaseIterable {
        case health, maxHealth, soul, maxSoul

        var isHealth: Bool { self == .health || self == .maxHealth }
        var isMaximum: Bool { self == .maxHealth || self == .maxSoul }
        func reading(_ status: Status) -> Int32? {
            switch self {
            case .health: status.health
            case .maxHealth: status.maxHealth
            case .soul: status.soul
            case .maxSoul: status.maxSoul
            }
        }
        func maximum(_ status: Status) -> Int32? { isHealth ? status.maxHealth : status.maxSoul }
        func owner(_ status: Status) -> String? { isHealth ? status.healthOwner : status.soulOwner }
        struct Reading {
            let value, maximum, current: Int32
            let owner: String?
        }
        func reading(match: Status?, map: MapVitals?) -> Reading? {
            if let match, match.consistent, match.ownerObservation == .present, match.roundEnded == false {
                guard let value = reading(match), let cap = maximum(match),
                      let current = isHealth ? match.health : match.soul else { return nil }
                return .init(value: value, maximum: cap, current: current, owner: owner(match))
            }
            // Never present a stale map wrapper while the match scene is still
            // live but its exact owner was lost during a transition.
            if match?.ownerObservation == .present && match?.roundEnded != true { return nil }
            guard let map, let current = isHealth ? map.health : map.soul,
                  let cap = isHealth ? map.maxHealth : map.maxSoul, current >= 0, cap >= 0 else { return nil }
            return .init(value: isMaximum ? cap : current, maximum: cap,
                         current: current, owner: isHealth ? map.healthOwner : map.soulOwner)
        }
        func accepts(_ amount: Int32) -> Bool {
            amount >= (isMaximum ? 1 : 0) && (self != .maxHealth || amount <= 99)
        }
    }

    struct VitalRequest: Codable {
        let vital: Vital
        let owner: String
        let value: Int32

        init(_ params: BackendFields) throws {
            guard Set(params.keys) == ["vital", "vitalOwner", "value"],
                  case .string(let id) = params["vital"], let vital = Vital(rawValue: id),
                  case .string(let owner) = params["vitalOwner"], validOwner(owner),
                  let raw = params["value"]?.number, let value = Int32(exactly: raw),
                  vital.accepts(value) else { throw WorkerFailure.invalid("Invalid vital edit.") }
            self.vital = vital
            self.owner = owner
            self.value = value
        }

        private func admits(_ status: DemonicMahjongNativeStatus) -> Bool {
            guard status.runtimeReady, vital != .maxHealth || status.oneHealthEnabled != true,
                  let reading = vital.reading(match: status.match, map: status.mapVitals),
                  reading.owner == owner, vital.isMaximum || value <= reading.maximum else { return false }
            return true
        }

        private struct NativeReceipt: Decodable {
            let command, owner: String
            let vital: Vital
            let requested: Int32
            let actual: Int32?
            let status: DemonicMahjongNativeStatus
        }

        private func decode(_ data: Data) -> DemonicMahjongMutation.Receipt? {
            guard let receipt = try? JSONDecoder().decode(NativeReceipt.self, from: data),
                  receipt.command == "match_vital", receipt.owner == owner, receipt.vital == vital,
                  receipt.requested == value, receipt.actual == value,
                  receipt.status.consistent, admits(receipt.status),
                  let reading = vital.reading(match: receipt.status.match, map: receipt.status.mapVitals),
                  reading.value == value else { return nil }
            if (vital == .maxHealth || (vital == .maxSoul && receipt.status.match?.roundEnded != false)) && reading.current > value { return nil }
            return .init(status: receipt.status, proof: [
                "command": receipt.command, "owner": owner, "vital": vital.rawValue,
                "requested": value, "actual": value
            ])
        }

        func mutation() throws -> DemonicMahjongMutation {
            guard validOwner(owner), vital.accepts(value) else {
                throw WorkerFailure.invalid("Invalid vital receipt identity.")
            }
            return .init(method: "set_match_vital",
                packet: Data("match_vital:\(owner):\(vital.rawValue):\(value)".utf8),
                proofContext: try JSONEncoder().encode(self),
                definiteRefusals: [-20: WorkerFailure("stale_action", "demonicMahjong.issue.matchUnavailable")],
                admits: admits, decode: decode)
        }
    }

    struct ForceWinRequest: Codable {
        let owner: String
        let sceneInstance: Int32

        init(_ params: BackendFields) throws {
            guard Set(params.keys) == ["scoreOwner", "sceneInstance"],
                  case .string(let owner) = params["scoreOwner"], validOwner(owner),
                  let raw = params["sceneInstance"]?.number, let sceneInstance = Int32(exactly: raw),
                  sceneInstance != 0 else { throw WorkerFailure.invalid("Invalid match win owner.") }
            self.owner = owner
            self.sceneInstance = sceneInstance
        }

        private func admits(_ status: DemonicMahjongNativeStatus) -> Bool {
            guard status.runtimeReady, let match = status.match, match.consistent,
                  match.scoreOwner == owner, match.sceneInstance == sceneInstance,
                  match.canForceWin == true, match.roundEnded == false else { return false }
            return true
        }

        private struct NativeReceipt: Decodable {
            let command, owner: String
            let requested: Int32
            let actual: Int32?
            let status: DemonicMahjongNativeStatus
        }

        private func decode(_ data: Data) -> DemonicMahjongMutation.Receipt? {
            guard let receipt = try? JSONDecoder().decode(NativeReceipt.self, from: data),
                  receipt.command == "match_force_win", receipt.owner == owner,
                  receipt.requested == 1, receipt.actual == 1,
                  receipt.status.consistent, let match = receipt.status.match, match.consistent,
                  match.ownerObservation == .present, match.sceneInstance == sceneInstance,
                  match.roundEnded == true, match.scoreOwner == nil, match.canForceWin != true,
                  let player = match.playerScore.flatMap(exactDecimal),
                  let opponent = match.opponentScore.flatMap(exactDecimal), player > opponent else { return nil }
            return .init(status: receipt.status, proof: [
                "command": receipt.command, "owner": owner, "sceneInstance": sceneInstance,
                "settlementStarted": true
            ])
        }

        func mutation() throws -> DemonicMahjongMutation {
            guard validOwner(owner), sceneInstance != 0 else {
                throw WorkerFailure.invalid("Invalid match-win receipt identity.")
            }
            return .init(method: "win_match", packet: Data("match_force_win:\(owner)".utf8),
                proofContext: try JSONEncoder().encode(self),
                definiteRefusals: [-20: WorkerFailure("stale_action", "demonicMahjong.issue.matchUnavailable")],
                admits: admits, decode: decode)
        }
    }

    private static func exactDecimal(_ text: String) -> Decimal? {
        let unsigned = text.first == "-" ? text.dropFirst() : text[...]
        let parts = unsigned.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), !parts.contains(where: { $0.isEmpty || !$0.utf8.allSatisfy { (48...57).contains($0) } }),
              let value = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")), !value.isNaN else { return nil }
        return value
    }

    enum ScoreSide: String, Codable, CaseIterable {
        case player, opponent

        var control: String { self == .player ? "playerScore" : "opponentScore" }
        func reading(_ status: Status) -> String? { self == .player ? status.playerScore : status.opponentScore }
    }

    private static let scoreMaximum: Int64 = 1_000_000_000_000_000

    struct ScoreRequest: Codable {
        let side: ScoreSide
        let owner: String
        let value: Int64

        init(_ params: BackendFields) throws {
            guard Set(params.keys) == ["scoreOwner", "side", "value"],
                  case .string(let side) = params["side"], let side = ScoreSide(rawValue: side),
                  case .string(let owner) = params["scoreOwner"], validOwner(owner),
                  let raw = params["value"]?.number, let value = Int64(exactly: raw),
                  (0...scoreMaximum).contains(value) else {
                throw WorkerFailure.invalid("Invalid score edit.")
            }
            self.side = side
            self.owner = owner
            self.value = value
        }

        private var valid: Bool { validOwner(owner) && (0...scoreMaximum).contains(value) }
        private var packet: Data { Data("match_score:\(owner):\(side.rawValue):\(value)".utf8) }

        private func admits(_ status: DemonicMahjongNativeStatus) -> Bool {
            guard status.runtimeReady, let match = status.match, match.consistent,
                  match.scoreOwner == owner, match.roundEnded == false,
                  side.reading(match) != nil else { return false }
            return true
        }

        private struct NativeReceipt: Decodable {
            let command, owner: String
            let side: ScoreSide
            let requested: Int64
            let actual: String?
            let status: DemonicMahjongNativeStatus
        }

        private func decode(_ data: Data) -> DemonicMahjongMutation.Receipt? {
            guard let receipt = try? JSONDecoder().decode(NativeReceipt.self, from: data),
                  receipt.command == "match_score", receipt.owner == owner, receipt.side == side,
                  receipt.requested == value, receipt.status.consistent, admits(receipt.status),
                  let actual = receipt.actual, integerScore(actual) == .integer(value),
                  let current = receipt.status.match.flatMap(side.reading),
                  integerScore(current) == .integer(value) else { return nil }
            return .init(status: receipt.status, proof: [
                "command": receipt.command, "owner": owner, "side": side.rawValue,
                "requested": value, "actual": actual
            ])
        }

        func mutation() throws -> DemonicMahjongMutation {
            guard valid else { throw WorkerFailure.invalid("Invalid score receipt identity.") }
            return .init(method: "set_match_score", packet: packet,
                proofContext: try JSONEncoder().encode(self),
                definiteRefusals: [-20: WorkerFailure("stale_action", "demonicMahjong.issue.matchUnavailable")],
                admits: admits, decode: decode)
        }
    }

    /// Preserve integral Decimal values without passing through binary floating
    /// point. Non-integral or out-of-representation readings remain exact text.
    static func integerScore(_ value: String) -> BackendValue? {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), let whole = parts.first, !whole.isEmpty,
              parts.count == 1 || (!parts[1].isEmpty && parts[1].allSatisfy { $0 == "0" }) else { return nil }
        if let number = Int64(whole) { return .integer(number) }
        if let number = UInt64(whole) { return .unsigned(number) }
        return nil
    }

    static func validOwner(_ token: String) -> Bool {
        token.utf8.count == 32 && token.utf8.allSatisfy {
            (48...57).contains($0) || (97...102).contains($0)
        }
    }

    static func recover(method: String, proofContext: Data) throws -> DemonicMahjongMutation? {
        switch method {
        case "set_draws_remaining": return try JSONDecoder().decode(DrawRequest.self, from: proofContext).mutation()
        case "set_match_score": return try JSONDecoder().decode(ScoreRequest.self, from: proofContext).mutation()
        case "set_match_win_slots": return try JSONDecoder().decode(WinRequest.self, from: proofContext).mutation()
        case "set_match_vital": return try JSONDecoder().decode(VitalRequest.self, from: proofContext).mutation()
        case "win_match": return try JSONDecoder().decode(ForceWinRequest.self, from: proofContext).mutation()
        default: return nil
        }
    }

    static func project(_ state: inout WorkbenchState, status: Status?, mapVitals: MapVitals? = nil, writable: Bool) {
        let notConnected = WorkbenchState.Text("demonicMahjong.issue.notConnected")
        let matchOnly = state.connected ? WorkbenchState.Text("demonicMahjong.issue.matchOnly") : notConnected
        let runUnavailable = state.connected ? WorkbenchState.Text("demonicMahjong.issue.matchUnavailable") : notConnected
        let exactStatus = status
        let status = status.flatMap { $0.consistent ? $0 : nil }
        for vital in Vital.allCases {
            let resource = state.connected ? vital.reading(match: exactStatus, map: mapVitals) : nil
            let reading = resource.map { BackendValue.integer(Int64($0.value)) }
            let cap = resource.map { BackendValue.integer(Int64($0.maximum)) }
            let owner = resource?.owner
            let admitted = writable && owner.map(validOwner) == true
            state.controls[vital.rawValue] = .init(value: reading,
                issue: admitted ? nil : runUnavailable,
                binding: admitted ? ["vitalOwner": .string(owner!)] : nil,
                maximum: vital.isMaximum ? nil : cap,
                ceiling: vital.isMaximum ? nil : cap)
        }
        let current = state.connected ? status?.drawsLeft.flatMap { $0 >= 0 ? BackendValue.integer(Int64($0)) : nil } : nil
        let binding: BackendFields? = status?.drawOwner.flatMap { validOwner($0) ? ["drawOwner": .string($0)] : nil }
        let admitted = writable && status?.roundEnded == false && current != nil && binding != nil
        state.controls["drawsRemaining"] = .init(value: current,
            issue: admitted ? nil : matchOnly,
            binding: admitted ? binding : nil)
        let winTotal = state.connected ? status?.winSlots.map { BackendValue.integer(Int64($0)) } : nil
        let winRemaining = state.connected ? status?.winsRemaining : nil
        let winBinding: BackendFields? = status?.winOwner.flatMap { validOwner($0) ? ["winOwner": .string($0)] : nil }
        let winReady = writable && status?.roundEnded == false && winTotal != nil && winBinding != nil
        state.controls["winSlots"] = .init(value: winTotal,
            issue: winReady ? nil : matchOnly,
            binding: winReady ? winBinding : nil,
            minimum: winTotal == nil ? nil : status?.huSlotCursor.map { .integer(Int64($0)) },
            detail: winRemaining.map { .init("demonicMahjong.win.remaining", arguments: [String($0)]) })
        let scoreBinding: BackendFields? = status?.scoreOwner.flatMap {
            validOwner($0) ? ["scoreOwner": .string($0)] : nil
        }
        let forceWinBinding: BackendFields? = status.flatMap { match in
            guard state.connected, writable, match.canForceWin == true, match.roundEnded == false,
                  let owner = match.scoreOwner, validOwner(owner), let scene = match.sceneInstance else { return nil }
            return ["scoreOwner": .string(owner), "sceneInstance": .integer(Int64(scene))]
        }
        state.controls["autoWin"] = .init(issue: forceWinBinding == nil ? matchOnly : nil,
            binding: forceWinBinding)
        for side in ScoreSide.allCases {
            let reading = state.connected ? status.flatMap(side.reading) : nil
            let score = reading.flatMap(integerScore)
            let scoreReady = writable && status?.roundEnded == false && score != nil && scoreBinding != nil
            let precision = reading != nil && score == nil
            state.controls[side.control] = .init(value: score,
                issue: scoreReady ? nil : (precision ? .init("demonicMahjong.issue.scorePrecision") : matchOnly),
                binding: scoreReady ? scoreBinding : nil,
                detail: precision ? .init("demonicMahjong.score.reading", arguments: [reading!]) : nil)
        }
    }
}
