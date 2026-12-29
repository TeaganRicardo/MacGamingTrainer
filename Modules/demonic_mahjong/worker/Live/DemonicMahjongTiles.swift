import Foundation

enum DemonicMahjongTiles {
    struct Row: Decodable, Equatable {
        let instance, face: Int32
    }
    struct Zone: Decodable {
        let owner: String?
        let version: Int32
        let writable: Bool
        let replaceAvailable: Bool?
        let faces: [Int32]
        let rows: [Row]

        func consistent(hand: Bool) -> Bool {
            rows.count <= 512 && !faces.isEmpty && Set(faces).count == faces.count &&
                faces.allSatisfy { (1...34).contains($0) } &&
                rows.allSatisfy { (0...34).contains($0.face) && (hand ? $0.instance != 0 : $0.instance == 0) } &&
                (!hand || rows.count == Set(rows.map(\.instance)).count) &&
                (owner.map(DemonicMahjongProgression.validToken) ?? true)
        }

        func selection(_ index: Int) -> String? {
            guard let owner, rows.indices.contains(index), rows[index].face > 0 else { return nil }
            let row = rows[index]
            return "\(owner):\(version):\(index):\(row.instance):\(row.face)"
        }
    }
    struct Status: Decodable {
        let hand, deck: Zone?
    }
    enum Operation: String, Codable, CaseIterable {
        case replaceHand = "replace_hand_tile"
        case removeDeck = "remove_deck_tile"
        case addDeck = "add_deck_tile"
        case replaceDeck = "replace_deck_tile"
        var hand: Bool { self == .replaceHand }
        var replaces: Bool { hand || self == .replaceDeck }
    }
    struct Request: Codable {
        let operation: Operation
        let owner: String
        let version, index, instance, face, target: Int32

        init(command: String, fields: BackendFields) throws {
            guard let operation = Operation(rawValue: command),
                  case .string(let owner) = fields["tileOwner"], DemonicMahjongProgression.validToken(owner) else {
                throw WorkerFailure.invalid("Invalid tile owner.")
            }
            self.operation = operation
            self.owner = owner
            if operation == .addDeck {
                guard Set(fields.keys) == ["tileOwner", "tileVersion", "kind"],
                      let raw = fields["tileVersion"]?.number, let version = Int32(exactly: raw),
                      case .string(let kind) = fields["kind"], let target = Int32(kind), String(target) == kind else {
                    throw WorkerFailure.invalid("Invalid deck addition.")
                }
                self.version = version
                index = -1; instance = 0; face = 0; self.target = target
            } else {
                let keys: Set<String> = operation.replaces ? ["tileOwner", "tile", "kind"] : ["tileOwner", "tile"]
                guard Set(fields.keys) == keys, case .string(let tile) = fields["tile"] else {
                    throw WorkerFailure.invalid("Invalid selected tile.")
                }
                let tokens = tile.split(separator: ":", omittingEmptySubsequences: false)
                guard tokens.count == 5, tokens[0] == owner,
                      let version = Int32(tokens[1]), let index = Int32(tokens[2]),
                      let instance = Int32(tokens[3]), let face = Int32(tokens[4]),
                      tile == "\(owner):\(version):\(index):\(instance):\(face)" else {
                    throw WorkerFailure.invalid("Invalid physical tile selection.")
                }
                self.version = version; self.index = index; self.instance = instance; self.face = face
                if operation.replaces {
                    guard case .string(let kind) = fields["kind"], let target = Int32(kind), String(target) == kind else {
                        throw WorkerFailure.invalid("Invalid replacement face.")
                    }
                    self.target = target
                } else { target = 0 }
            }
            guard valid else { throw WorkerFailure.invalid("Invalid tile operation.") }
        }

        private var valid: Bool {
            DemonicMahjongProgression.validToken(owner) &&
                (operation == .addDeck ? index == -1 && instance == 0 && face == 0 :
                    (0..<512).contains(index) && (1...34).contains(face) && (operation.hand ? instance != 0 : instance == 0)) &&
                (operation == .removeDeck ? target == 0 : (1...34).contains(target))
        }
        var selection: String { "\(version):\(index):\(instance):\(face):\(target)" }
        var selectedTile: String { "\(owner):\(version):\(index):\(instance):\(face)" }
        private var expected: Int32 { operation == .removeDeck ? face : target }
        private func zone(_ status: DemonicMahjongNativeStatus) -> Zone? {
            guard status.runtimeReady, let zone = operation.hand ? status.tiles?.hand : status.tiles?.deck,
                  zone.consistent(hand: operation.hand), zone.owner == owner else { return nil }
            return zone
        }
        private func admits(_ status: DemonicMahjongNativeStatus) -> Bool {
            guard let zone = zone(status), zone.writable, zone.version == version else { return false }
            if operation == .addDeck { return zone.rows.count < 512 && zone.faces.contains(target) }
            guard zone.rows.indices.contains(Int(index)), zone.rows[Int(index)] == Row(instance: instance, face: face) else { return false }
            return operation == .removeDeck || (zone.replaceAvailable == true && zone.faces.contains(target))
        }
        private struct Receipt: Decodable {
            let command, owner, selection: String
            let requested: Int32
            let actual: Int32?
            let status: DemonicMahjongNativeStatus?
        }
        private func decode(_ bytes: Data) -> DemonicMahjongMutation.Receipt? {
            guard let receipt = try? JSONDecoder().decode(Receipt.self, from: bytes),
                  receipt.command == operation.rawValue, receipt.owner == owner, receipt.selection == selection,
                  receipt.requested == expected, receipt.actual == expected,
                  let status = receipt.status, status.consistent, let zone = zone(status) else { return nil }
            switch operation {
            case .replaceHand:
                guard zone.rows.contains(Row(instance: instance, face: target)) else { return nil }
            case .removeDeck:
                // Native proves the complete ordered sequence against its
                // before-image; a shifted duplicate face is not a new owner.
                guard zone.version != version else { return nil }
            case .replaceDeck:
                guard zone.rows.indices.contains(Int(index)), zone.rows[Int(index)] == .init(instance: 0, face: target),
                      zone.version != version || face == target else { return nil }
            case .addDeck:
                guard zone.version != version, zone.rows.last == .init(instance: 0, face: target) else { return nil }
            }
            return .init(status: status, proof: ["owner": owner, "selection": selection, "requested": Int(expected), "actual": Int(expected)])
        }
        func mutation() throws -> DemonicMahjongMutation {
            guard valid else { throw WorkerFailure.invalid("Invalid tile receipt identity.") }
            return .init(method: operation.rawValue, packet: Data("\(operation.rawValue):\(owner):\(selection)".utf8),
                         proofContext: try JSONEncoder().encode(self),
                         definiteRefusals: [-20: WorkerFailure("stale_action", "demonicMahjong.issue.matchUnavailable")],
                         admits: admits, decode: decode)
        }
        static func recoveryExpectation(method: String, context: Data) -> DemonicMahjongMutation? {
            guard let expected = try? JSONDecoder().decode(Self.self, from: context),
                  method == expected.operation.rawValue else { return nil }
            return try? expected.mutation()
        }

        func replacement(_ status: Status?) -> WorkbenchState.Control.SelectionReplacement? {
            guard operation.replaces, let zone = operation.hand ? status?.hand : status?.deck,
                  zone.owner == owner else { return nil }
            let i: Int
            if operation.hand {
                guard let physical = zone.rows.firstIndex(of: Row(instance: instance, face: target)) else { return nil }
                i = physical
            } else {
                i = Int(index)
                guard zone.rows.indices.contains(i), zone.rows[i] == Row(instance: 0, face: target),
                      zone.version != version || face == target else { return nil }
            }
            guard let successor = zone.selection(i), successor != selectedTile else { return nil }
            return .init(previous: selectedTile, successor: successor)
        }
    }

    private static func name(_ face: Int32) -> [String: String] {
        if face <= 27 {
            let index = Int((face - 1) / 9), number = (face - 1) % 9 + 1
            return ["en": "\(number) \(["Characters", "Dots", "Bamboo"][index])",
                    "zh-CN": "\(["一","二","三","四","五","六","七","八","九"][Int(number-1)])\(["万","筒","条"][index])"]
        }
        let index = Int(face-28)
        return ["en": ["East","South","West","North","Red Dragon","White Dragon","Green Dragon"][index],
                "zh-CN": ["东","南","西","北","中","白","发"][index]]
    }
    static func project(_ state: inout WorkbenchState, status: Status?, writable: Bool,
                        replacement: WorkbenchState.Control.SelectionReplacement? = nil) {
        let unavailable = WorkbenchState.Text("demonicMahjong.issue.matchUnavailable")
        for (hand, zone, inputID, actionID) in [(true,status?.hand,"handTileInstance","replaceHandTile"),
                                                (false,status?.deck,"deckTileInstance","removeDeckTile")] {
            let zone = state.connected && zone?.consistent(hand: hand) == true ? zone : nil
            let choices = zone.map { zone in zone.rows.enumerated().compactMap { i,row -> WorkbenchState.Choice? in
                guard let id = zone.selection(i) else { return nil }
                return .init(id: id, names: name(row.face).mapValues { "\(i+1) · \($0)" })
            }} ?? []
            let owner = zone?.owner
            let admitted = writable && zone?.writable == true && owner != nil
            let ownerBinding = owner.map { ["tileOwner": BackendValue.string($0)] }
            state.controls[inputID] = .init(issue: choices.isEmpty ? unavailable : nil,
                choices: choices, selected: choices.first.map { .string($0.id) }, selectionOwner: ownerBinding,
                selectionReplacement: choices.contains { $0.id == replacement?.successor } ? replacement : nil)
            let allowed = admitted ? choices.map(\.id) : []
            state.controls[actionID] = .init(issue: allowed.isEmpty ? unavailable : nil,
                                              binding: allowed.isEmpty ? nil : ownerBinding, allowedSubjects: allowed)
            if !hand {
                let replaceAllowed = admitted && zone?.replaceAvailable == true ? choices.map(\.id) : []
                state.controls["replaceDeckTile"] = .init(issue: replaceAllowed.isEmpty ? unavailable : nil,
                    binding: replaceAllowed.isEmpty ? nil : ownerBinding, allowedSubjects: replaceAllowed)
            }
            if let zone {
                let list = hand ? "mahjong-hand-faces" : "mahjong-deck-faces"
                var lists = state.lists ?? [:]
                lists[list] = zone.faces.map { .init(id: String($0), names: name($0)) }
                state.lists = lists
                let variants = Dictionary(uniqueKeysWithValues: zone.rows.indices.compactMap { i -> (String, WorkbenchState.InputVariant)? in
                    guard let id = zone.selection(i) else { return nil }
                    return (id, .init(value: .string(String(zone.rows[i].face)), list: list))
                })
                state.controls[hand ? "handTileKind" : "deckTileKind"] = .init(variants: variants)
            } else { state.controls[hand ? "handTileKind" : "deckTileKind"] = .init(issue: unavailable) }
            if !hand {
                let addChoices = zone?.faces.map { WorkbenchState.Choice(id: String($0), names: name($0)) } ?? []
                let addReady = admitted && zone.map { $0.rows.count < 512 } == true && !addChoices.isEmpty
                var addBinding = ownerBinding
                if let zone { addBinding?["tileVersion"] = .integer(Int64(zone.version)) }
                state.controls["addDeckTileChoice"] = .init(issue: addChoices.isEmpty ? unavailable : nil, choices: addChoices,
                    selected: addChoices.first.map { .string($0.id) })
                state.controls["addDeckTile"] = .init(issue: addReady ? nil : unavailable, binding: addReady ? addBinding : nil)
            }
        }
        // Unsupported dependent previews cannot remain attached to their
        // previous fake subject IDs after actual owned choices appear.
        for id in ["handTileSpirit","handTileVariant","deckTileSpirit","deckTileVariant"] {
            state.controls[id] = .init(issue: .init("demonicMahjong.issue.planned"))
        }
    }
}
