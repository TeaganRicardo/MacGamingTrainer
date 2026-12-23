import CoreFoundation
import Foundation

/// A door number or display name can survive a native reroll. Only the
/// observed opaque token owns the choice and its subsequent cancellation.
struct HadesExitChoice {
    typealias Row = [String: Any]
    let values: [String: String]
    private let doorToken: Data
    private let before: Doors
    private let expected: Lease?

    private struct Lease: Equatable {
        let token: Data
        let room: String
        let reward: String?

        func editsReward(in door: Row) -> Bool {
            reward != nil && (room == "current" || room == door["roomKind"] as? String)
        }

        /// The native reward shows an immediate edit. A reservation projects a
        /// preview only.
        func shows(_ actual: String) -> Bool {
            reward.map { actual == $0 || actual == $0 + "RunProgress" } ?? false
        }
    }

    /// Duplicate door or lease tokens make the entire receipt ambiguous, even
    /// when the selected row in isolation would look correct.
    private struct Doors {
        var rows = [Data: Row]()
        var leases = [Data: Lease]()
        var tokens = Set<Data>()

        init?(_ world: Row) {
            guard let doors = world["doors"] as? [Row] else { return nil }
            for door in doors {
                guard let token = door["doorToken"] as? String, !token.isEmpty else { return nil }
                let key = Data(token.utf8)
                guard rows.updateValue(door, forKey: key) == nil else { return nil }
                guard let raw = door["activeLease"] else { continue }
                guard let value = raw as? [String: String],
                      let id = value["leaseToken"], !id.isEmpty, tokens.insert(Data(id.utf8)).inserted,
                      let room = value["room"], !room.isEmpty else { return nil }
                leases[key] = Lease(token: Data(id.utf8), room: room, reward: value["reward"])
            }
        }
    }

    init(action: SelectedWorkerCommand, params: Row, world: Row, requestID: String) throws {
        let invalid = WorkerFailure("invalid_value", "hades.error.invalidValue")
        let stale = WorkerFailure("runtime_not_ready", "hades.error.staleDoor")
        let unavailable = WorkerFailure("runtime_not_ready", "hades.error.worldUnavailable")
        guard let token = params["doorToken"] as? String, !token.isEmpty else {
            throw WorkerFailure("stale_door", "hades.error.staleDoor")
        }
        doorToken = Data(token.utf8)
        guard let doors = Doors(world), let door = doors.rows[doorToken] else { throw stale }
        before = doors
        switch action {
        case .applyWorldExit:
            let leaseToken = Self.token(requestID)
            guard doors.leases[doorToken] == nil, !doors.tokens.contains(leaseToken) else { throw stale }
            guard let room = params["room"] as? String,
                  ["current", "combat", "story", "shop", "reprieve", "miniboss"].contains(room) else { throw invalid }
            let targets = door["targets"] as? [Row] ?? []
            func enabled(_ kind: String, _ id: String) -> Row? {
                targets.first {
                    guard $0["kind"] as? String == kind, $0["id"] as? String == id,
                          let flag = $0["enabled"] as? NSNumber else { return false }
                    return CFGetTypeID(flag) == CFBooleanGetTypeID() && flag.boolValue
                }
            }
            guard let category = enabled("roomCategory", room) else { throw unavailable }
            var applying = ["doorToken": token, "room": room]
            if let raw = params["reward"], !(raw is NSNull) {
                guard let reward = raw as? String, !reward.isEmpty else { throw invalid }
                guard let accepts = category["acceptsReward"] as? NSNumber,
                      CFGetTypeID(accepts) == CFBooleanGetTypeID(), accepts.boolValue,
                      enabled("reward", reward) != nil else { throw unavailable }
                applying["reward"] = reward
            } else if room == "current" { throw invalid }
            values = applying
            expected = Lease(token: leaseToken, room: room, reward: applying["reward"])
        case .cancelWorldExit:
            guard let lease = params["leaseToken"] as? String, (1...384).contains(lease.unicodeScalars.count) else {
                throw WorkerFailure("stale_door", "hades.error.staleDoor")
            }
            guard doors.leases[doorToken]?.token == Data(lease.utf8) else { throw stale }
            values = ["doorToken": token, "leaseToken": lease]
            expected = nil
        default: throw invalid
        }
    }

    func matches(_ world: Row) -> Bool {
        guard let after = Doors(world), let door = after.rows[doorToken],
              after.leases[doorToken] == expected else { return false }
        // A native reroll may remove a sibling. All surviving leases must
        // match their prior owners; no new or migrated lease is authorized.
        let siblings = before.leases.filter { $0.key != doorToken && after.rows[$0.key] != nil }
        guard after.leases.filter({ $0.key != doorToken }) == siblings else { return false }
        for key in siblings.keys {
            guard let priorReward = before.rows[key]?["reward"] as? String,
                  after.rows[key]?["reward"] as? String == priorReward else { return false }
        }
        guard let prior = before.rows[doorToken], let actual = door["reward"] as? String else { return false }
        // Reservations project a preview only: neither Apply nor Cancel
        // changes the native reward. Immediate edits do change that field.
        guard let expected else {
            guard let cancelled = before.leases[doorToken], !after.tokens.contains(cancelled.token) else { return false }
            return cancelled.editsReward(in: prior) || actual == prior["reward"] as? String
        }
        if expected.editsReward(in: prior) { return expected.shows(actual) }
        return actual == prior["reward"] as? String
    }

    private static func token(_ requestID: String) -> Data { Data(("exit:" + requestID).utf8) }

    /// Whether some door carries this request's choice, for a worker that did
    /// not see the doors before it.
    static func applied(_ world: Row, requestID: String) -> Bool {
        guard let doors = Doors(world), let (key, lease) = doors.leases.first(where: { $0.value.token == token(requestID) }),
              let door = doors.rows[key], let actual = door["reward"] as? String else { return false }
        return !lease.editsReward(in: door) || lease.shows(actual)
    }

    /// Whether the doors are unambiguous. A cancelled lease leaves nothing
    /// else to compare.
    static func readable(_ world: Row) -> Bool { Doors(world) != nil }
}
