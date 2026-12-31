import Foundation

/// Queueing is an exact receipt of a future roll arrangement, not evidence
/// that the event has occurred. Native matching verifies consumption later.
enum DemonicMahjongEventChoice {
    struct Row: Decodable, Equatable {
        let index: Int32
        let term: String
        var key: String { "\(index):\(term)" }
        var valid: Bool { (0..<128).contains(index) && DemonicMahjongEventChoice.names(term) != nil }
        var labels: [String: String] {
            (DemonicMahjongEventChoice.names(term) ?? [:]).mapValues { "\(index + 1) · \($0)" }
        }
    }
    private static let prefix = "MapEventNode/Name_"
    private static let duplicateEventIDs: Set<Int> = [23, 24]
    static func eventID(_ term: String) -> Int? {
        guard term.hasPrefix(prefix), let id = Int(term.dropFirst(prefix.count)),
              (1...32).contains(id), term == prefix + String(id) else { return nil }
        return id
    }
    static func names(_ term: String) -> [String: String]? {
        guard let id = eventID(term) else { return nil }
        let key = "demonicMahjong.event.\(id)"
        return [
            "en": BackendFiles.localizedText(key, "en"),
            "zh-CN": BackendFiles.localizedText(key, "zh-CN"),
        ]
    }
    private static func disambiguationDetail(_ id: Int) -> [WorkbenchState.Text] {
        duplicateEventIDs.contains(id) ? [.init("demonicMahjong.choice.entryId", arguments: [String(id)])] : []
    }
    struct Status: Decodable {
        let owner: String?
        let version: Int32
        let available: Bool
        let target: Int32
        let term: String?
        let state: String
        let choices: [Row]
        let pendingOwner: String?
        let pendingVersion: Int32?
        var consistent: Bool {
            ["idle","armed","applied","expired","unconfirmed"].contains(state) &&
                (state == "idle" ? target == -1 && term == nil :
                    (0..<128).contains(target) && term.flatMap(DemonicMahjongEventChoice.names) != nil) &&
                choices.count <= 128 && choices.allSatisfy(\.valid) &&
                Set(choices.map(\.index)).count == choices.count &&
                (owner.map(DemonicMahjongProgression.validToken) ?? !available) &&
                (available ? !choices.isEmpty && owner != nil : choices.isEmpty) &&
                (state == "armed" ? pendingOwner.map(DemonicMahjongProgression.validToken) == true && pendingVersion != nil :
                    pendingOwner == nil && pendingVersion == nil)
        }
    }
    struct Request: Codable {
        let owner: String
        let version, target: Int32
        let term: String?
        init(command: String, fields: BackendFields) throws {
            guard command == "next_event", Set(fields.keys) == ["eventOwner","eventVersion","event"],
                  case .string(let owner) = fields["eventOwner"], DemonicMahjongProgression.validToken(owner),
                  let raw = fields["eventVersion"]?.number, let version = Int32(exactly: raw),
                  case .string(let key) = fields["event"] else {
                throw WorkerFailure.invalid("Invalid next event arrangement.")
            }
            self.owner = owner; self.version = version
            if key == "-1" { target = -1; term = nil }
            else {
                let parts = key.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                guard parts.count == 2, let index = Int32(parts[0]), String(index) == String(parts[0]),
                      (0..<128).contains(index), DemonicMahjongEventChoice.names(String(parts[1])) != nil else {
                    throw WorkerFailure.invalid("Invalid current event selection.")
                }
                target = index; term = String(parts[1])
            }
        }
        private var valid: Bool {
            DemonicMahjongProgression.validToken(owner) &&
                (target == -1 ? term == nil : (0..<128).contains(target) && term.flatMap(DemonicMahjongEventChoice.names) != nil)
        }
        private func admits(_ native: DemonicMahjongNativeStatus) -> Bool {
            guard native.runtimeReady, let event = native.eventChoice, event.consistent else { return false }
            if target == -1 { return event.state == "armed" && event.pendingOwner == owner && event.pendingVersion == version }
            return event.available && event.owner == owner && event.version == version &&
                event.choices.contains { $0.index == target && $0.term == term }
        }
        private struct Receipt: Decodable {
            let command, owner: String
            let requested: Int32
            let actual: Int32?
            let status: DemonicMahjongNativeStatus?
        }
        private func decode(_ data: Data) -> DemonicMahjongMutation.Receipt? {
            guard let receipt = try? JSONDecoder().decode(Receipt.self, from: data),
                  receipt.command == "next_event", receipt.owner == owner,
                  receipt.requested == target, receipt.actual == target, let status = receipt.status,
                  status.consistent, let event = status.eventChoice, event.consistent,
                  event.target == target, event.term == term,
                  event.state == (target == -1 ? "idle" : "armed"),
                  target == -1 || (event.owner == owner && event.version == version &&
                    (!event.available || event.choices.contains { $0.index == target && $0.term == term })) else {
                return nil
            }
            return .init(status: status, proof: ["owner": owner, "requested": Int(target), "actual": Int(target)])
        }
        func mutation() throws -> DemonicMahjongMutation {
            guard valid else { throw WorkerFailure.invalid("Invalid retained event arrangement.") }
            return .init(method: "next_event", packet: Data("next_event:\(owner):\(version):\(target)".utf8),
                proofContext: try JSONEncoder().encode(self),
                definiteRefusals: [-20: WorkerFailure("stale_action", "demonicMahjong.issue.eventUnavailable")],
                admits: admits, decode: decode)
        }
        static func recoveryExpectation(method: String, context: Data) -> DemonicMahjongMutation? {
            guard method == "next_event", let expected = try? JSONDecoder().decode(Self.self, from: context) else { return nil }
            return try? expected.mutation()
        }
    }
    static func project(_ state: inout WorkbenchState, status: Status?, writable: Bool) {
        let unavailable = WorkbenchState.Text(state.connected ? "demonicMahjong.issue.eventUnavailable" : "demonicMahjong.issue.notConnected")
        let event = state.connected && status?.consistent == true ? status : nil
        if let event, event.state == "armed", let owner = event.pendingOwner, let version = event.pendingVersion, let term = event.term {
            let chosen = Row(index:event.target,term:term)
            let detail = eventID(term).map(disambiguationDetail) ?? []
            state.controls["nextEventChoice"] = .init(value:.string("-1"),
                choices:[.init(id:"-1",names:chosen.labels,detail:detail.isEmpty ? nil : detail)],inputEnabled:false)
            state.controls["nextEvent"] = .init(issue:writable ? nil:unavailable,
                binding:writable ? ["eventOwner":.string(owner),"eventVersion":.integer(Int64(version))]:nil,
                button:.init("host.cancel"),latched:true)
            return
        }
        if !state.connected {
            let browse: [WorkbenchState.Choice] = (1...32).compactMap { id in
                let term = prefix + String(id)
                guard let labels = names(term) else { return nil }
                var detail = disambiguationDetail(id)
                detail.append(.init("demonicMahjong.issue.catalogBrowse"))
                return .init(id: "catalog:event:\(id)", names: labels, detail: detail, enabled: false, browsable: true)
            }
            state.controls["nextEventChoice"] = .init(issue: browse.isEmpty ? unavailable : nil, choices: browse)
            state.controls["nextEvent"] = .init(issue: unavailable)
            return
        }
        let choices:[WorkbenchState.Choice] = event?.available == true ?
            (event?.choices ?? []).map { row in
                let detail = eventID(row.term).map(disambiguationDetail) ?? []
                return .init(id: row.key, names: row.labels, detail: detail.isEmpty ? nil : detail)
            } : []
        let admitted = writable && !choices.isEmpty && event?.owner != nil
        let binding: BackendFields? = admitted ? [
            "eventOwner": .string(event!.owner!), "eventVersion": .integer(Int64(event!.version))
        ] : nil
        state.controls["nextEventChoice"] = .init(issue: choices.isEmpty ? unavailable : nil, choices:choices,
            selected:choices.first.map{.string($0.id)})
        state.controls["nextEvent"] = .init(issue: admitted ? nil : unavailable, binding: binding)
    }
}
