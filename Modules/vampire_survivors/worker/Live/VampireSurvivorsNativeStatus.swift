import Foundation

/// What the game library last read. A value it could not read is absent.
struct VampireSurvivorsNativeStatus: Decodable {
    struct Profile: Decodable {
        let owner: String
        let isAdventure: Bool
        let values: [String: Double]
        let powerUps: [String: Int]?
        let eggs: [String: Double]?
    }

    struct Equipment: Decodable {
        let instance, id, kind: String
        let level, maxLevel: Int
    }

    struct Run: Decodable {
        let owner: String
        let values: [String: Double]
        let equipment: [Equipment]?
    }

    let command: String
    let runtimeReady: Bool
    let isOnline: Bool?
    let isPaused: Bool
    let speedAvailable: Bool
    let speed: Double?
    let profile: Profile?
    let run: Run?
    let toggles: [String: Bool]
    let multipliers: [String: Int]

    /// Every trainer effect is held off unless the game confirms offline play.
    var offlinePlay: Bool { runtimeReady && isOnline == false }

    var consistent: Bool {
        let keys = VampireSurvivorsSettings.Key.allCases
        return command == "status"
            && (profile.map { Self.validOwner($0.owner) } ?? true)
            && (run.map { Self.validOwner($0.owner) } ?? true)
            && Set(toggles.keys) == Set(keys.filter(\.boolean).map(\.controlID))
            && Set(multipliers.keys) == Set(keys.filter { !$0.boolean && $0 != .speedPoints }.map(\.controlID))
    }

    static func validOwner(_ token: String) -> Bool {
        token.utf8.count == 32 && token.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

struct VampireSurvivorsNativeReceipt: Decodable {
    let command: String
    let confirmed: Bool
    let entries: [String: String]?
    let status: VampireSurvivorsNativeStatus
}

struct VampireSurvivorsMutation {
    struct Receipt {
        let status: VampireSurvivorsNativeStatus
        let proof: [String: Any]
    }

    let method: String
    let packet: Data
    let proofContext: Data
    let refusal: WorkerFailure
    let packetTimeout: TimeInterval
    let admits: (VampireSurvivorsNativeStatus) -> Bool
    let decode: (Data) -> Receipt?
}
