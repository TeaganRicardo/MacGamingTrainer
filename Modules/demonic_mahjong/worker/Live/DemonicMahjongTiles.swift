import Foundation

enum DemonicMahjongTiles {
    struct Row: Decodable, Equatable {
        let instance, face: Int32
        let variant, spirit: Int32?
        init(instance: Int32, face: Int32, variant: Int32? = nil, spirit: Int32? = nil) {
            self.instance = instance; self.face = face; self.variant = variant; self.spirit = spirit
        }
        func selected(instance: Int32, face: Int32) -> Bool { self.instance == instance && self.face == face }
    }
    struct Zone: Decodable {
        let owner: String?
        let version: Int32
        let writable: Bool
        let replaceAvailable, attachmentsAvailable, addHandAvailable, removeHandAvailable: Bool?
        let variants, spirits: [Int32]?
        let faces: [Int32]
        let rows: [Row]

        func consistent(hand: Bool) -> Bool {
            rows.count <= 512 && !faces.isEmpty && Set(faces).count == faces.count &&
                faces.allSatisfy { (1...34).contains($0) } &&
                rows.allSatisfy { (0...34).contains($0.face) && (hand ? $0.instance != 0 : $0.instance == 0) } &&
                (!hand || rows.count == Set(rows.map(\.instance)).count) &&
                [variants ?? [], spirits ?? []].allSatisfy { $0.count <= 64 && Set($0).count == $0.count &&
                    $0.allSatisfy { $0 > 0 } } &&
                (attachmentsAvailable != true || (hand && variants != nil && spirits != nil &&
                    rows.allSatisfy { ($0.variant ?? -1) >= 0 && ($0.spirit ?? -1) >= 0 })) &&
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
        case handSpirit = "set_hand_tile_spirit"
        case handVariant = "set_hand_tile_variant"
        case addHand = "add_hand_tile"
        case removeHand = "remove_hand_tile"
        var hand: Bool { self == .replaceHand || attachment || self == .addHand || self == .removeHand }
        var adds: Bool { self == .addHand || self == .addDeck }
        var removes: Bool { self == .removeHand || self == .removeDeck }
        var replaces: Bool { self == .replaceHand || self == .replaceDeck }
        var attachment: Bool { self == .handSpirit || self == .handVariant }
        var attachmentKey: String { self == .handSpirit ? "spirit" : "variant" }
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
            if operation.adds {
                guard Set(fields.keys) == ["tileOwner", "tileVersion", "kind"],
                      let raw = fields["tileVersion"]?.number, let version = Int32(exactly: raw),
                      case .string(let kind) = fields["kind"], let target = Int32(kind), String(target) == kind else {
                    throw WorkerFailure.invalid("Invalid deck addition.")
                }
                self.version = version
                index = -1; instance = 0; face = 0; self.target = target
            } else {
                let keys: Set<String> = operation.replaces ? ["tileOwner", "tile", "kind"] :
                    operation.attachment ? ["tileOwner", "tile", operation.attachmentKey] : ["tileOwner", "tile"]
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
                } else if operation.attachment {
                    guard case .string(let value) = fields[operation.attachmentKey], let id = Int32(value), String(id) == value else {
                        throw WorkerFailure.invalid("Invalid tile attachment.")
                    }
                    target = id
                } else { target = 0 }
            }
            guard valid else { throw WorkerFailure.invalid("Invalid tile operation.") }
        }

        private var valid: Bool {
            DemonicMahjongProgression.validToken(owner) &&
                (operation.adds ? index == -1 && instance == 0 && face == 0 :
                    (0..<512).contains(index) && (1...34).contains(face) && (operation.hand ? instance != 0 : instance == 0)) &&
                (operation.removes ? target == 0 : operation.attachment ? target >= 0 : (1...34).contains(target))
        }
        var selection: String { "\(version):\(index):\(instance):\(face):\(target)" }
        var selectedTile: String { "\(owner):\(version):\(index):\(instance):\(face)" }
        private var expected: Int32 { operation.removes ? face : target }
        private func zone(_ status: DemonicMahjongNativeStatus) -> Zone? {
            guard status.runtimeReady, let zone = operation.hand ? status.tiles?.hand : status.tiles?.deck,
                  zone.consistent(hand: operation.hand), zone.owner == owner else { return nil }
            return zone
        }
        private func admits(_ status: DemonicMahjongNativeStatus) -> Bool {
            guard let zone = zone(status), zone.writable, zone.version == version else { return false }
            if operation.adds { return zone.rows.count < 512 && zone.faces.contains(target) &&
                (operation == .addDeck || zone.addHandAvailable == true) }
            guard zone.rows.indices.contains(Int(index)), zone.rows[Int(index)].selected(instance: instance, face: face) else { return false }
            if operation.attachment {
                let catalog = operation == .handSpirit ? zone.spirits : zone.variants
                return zone.attachmentsAvailable == true && (target == 0 || catalog?.contains(target) == true)
            }
            return operation == .removeDeck || (operation == .removeHand && zone.removeHandAvailable == true) ||
                (operation.replaces && zone.replaceAvailable == true && zone.faces.contains(target))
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
                guard zone.rows.contains(where: { $0.selected(instance: instance, face: target) }) else { return nil }
            case .removeDeck:
                // Native proves the complete ordered sequence against its
                // before-image; a shifted duplicate face is not a new owner.
                guard zone.version != version else { return nil }
            case .replaceDeck:
                guard zone.rows.indices.contains(Int(index)), zone.rows[Int(index)].selected(instance: 0, face: target),
                      zone.version != version || face == target else { return nil }
            case .handSpirit, .handVariant:
                guard zone.rows.indices.contains(Int(index)), zone.rows[Int(index)].selected(instance: instance, face: face),
                    (operation == .handSpirit ? zone.rows[Int(index)].spirit : zone.rows[Int(index)].variant) == target else { return nil }
            case .addHand:
                // Native proves a new unique physical display of this exact
                // face while retaining all prior physical rows, even if sorted.
                guard zone.version != version, zone.rows.contains(where: { $0.face == target }) else { return nil }
            case .removeHand:
                guard zone.version != version, !zone.rows.contains(where: { $0.instance == instance }) else { return nil }
            case .addDeck:
                guard zone.version != version, zone.rows.last?.selected(instance: 0, face: target) == true else { return nil }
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
                guard let physical = zone.rows.firstIndex(where: { $0.selected(instance: instance, face: target) }) else { return nil }
                i = physical
            } else {
                i = Int(index)
                guard zone.rows.indices.contains(i), zone.rows[i].selected(instance: 0, face: target),
                      zone.version != version || face == target else { return nil }
            }
            guard let successor = zone.selection(i), successor != selectedTile else { return nil }
            return .init(previous: selectedTile, successor: successor)
        }
    }

    // Extracted from the exact installed I2 BaoLing/Individual/<id>/Name records;
    // display strings live in the pack's localization tables.
    private static let attachmentIDs: Set<Int32> = [
        0, 1, 2, 3, 4, 5, 8, 9, 10, 11, 12, 29, 33, 34, 35, 37, 9999,
        10014, 10015, 10016, 10017, 10018, 10019, 10020, 10021, 10022, 10023,
        10024, 10025, 10026, 10027, 10028, 10030, 10031, 10032, 10036, 10037, 10038,
    ]
    private static func attachmentName(_ id: Int32) -> [String: String]? {
        guard attachmentIDs.contains(id) else { return nil }
        let key = id == 0 ? "demonicMahjong.tileAttachment.none" : "demonicMahjong.tileCollection.\(id)"
        return [
            "en": BackendFiles.localizedText(key, "en"),
            "zh-CN": BackendFiles.localizedText(key, "zh-CN"),
        ]
    }
    static func name(_ face: Int32) -> [String: String] {
        let key = "demonicMahjong.tileFace.\(face)"
        return [
            "en": BackendFiles.localizedText(key, "en"),
            "zh-CN": BackendFiles.localizedText(key, "zh-CN"),
        ]
    }
    static func suitSection(_ face: Int32) -> WorkbenchState.Text {
        switch face {
        case 1...9: .init("demonicMahjong.tileSuit.characters")
        case 10...18: .init("demonicMahjong.tileSuit.dots")
        case 19...27: .init("demonicMahjong.tileSuit.bamboo")
        default: .init("demonicMahjong.tileSuit.honors")
        }
    }
    static func faceChoice(_ face: Int32, browse: Bool = false) -> WorkbenchState.Choice {
        if browse, var choice = DemonicMahjongInventory.browseChoice(id: String(face), names: name(face)) {
            choice.section = suitSection(face)
            return choice
        }
        return .init(id: String(face), names: name(face), section: suitSection(face))
    }
    private static func handAttachmentDetail(_ row: Row) -> [String: [String]]? {
        var en: [String] = [], zh: [String] = []
        if let variant = row.variant, variant > 0, let names = attachmentName(variant),
           let enName = names["en"], let zhName = names["zh-CN"] {
            en.append(enName); zh.append(zhName)
        }
        if let spirit = row.spirit, spirit > 0, let names = attachmentName(spirit),
           let enName = names["en"], let zhName = names["zh-CN"] {
            en.append(enName); zh.append(zhName)
        }
        return en.isEmpty ? nil : ["en": en, "zh-CN": zh]
    }
    static func project(_ state: inout WorkbenchState, status: Status?, writable: Bool,
                        replacement: WorkbenchState.Control.SelectionReplacement? = nil) {
        let unavailable = WorkbenchState.Text(state.connected ? "demonicMahjong.issue.matchOnly" : "demonicMahjong.issue.notConnected")
        for (hand, zone, inputID, actionID) in [(true,status?.hand,"handTileInstance","replaceHandTile"),
                                                (false,status?.deck,"deckTileInstance","removeDeckTile")] {
            let zone = state.connected && zone?.consistent(hand: hand) == true ? zone : nil
            let choices = zone.map { zone in zone.rows.enumerated().compactMap { i,row -> WorkbenchState.Choice? in
                guard let id = zone.selection(i) else { return nil }
                return .init(id: id, names: name(row.face).mapValues { "\(i+1) · \($0)" },
                             detailNames: hand ? handAttachmentDetail(row) : nil)
            }} ?? []
            let owner = zone?.owner
            let admitted = writable && zone?.writable == true && owner != nil
            let ownerBinding = owner.map { ["tileOwner": BackendValue.string($0)] }
            state.controls[inputID] = .init(issue: choices.isEmpty ? unavailable : nil,
                choices: choices, selected: choices.first.map { .string($0.id) }, selectionOwner: ownerBinding,
                selectionReplacement: choices.contains { $0.id == replacement?.successor } ? replacement : nil)
            let allowed = admitted && (!hand || zone?.replaceAvailable == true) ? choices.map(\.id) : []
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
                lists[list] = zone.faces.map { faceChoice($0) }
                state.lists = lists
                let variants = Dictionary(uniqueKeysWithValues: zone.rows.indices.compactMap { i -> (String, WorkbenchState.InputVariant)? in
                    guard let id = zone.selection(i) else { return nil }
                    return (id, .init(value: .string(String(zone.rows[i].face)), list: list))
                })
                state.controls[hand ? "handTileKind" : "deckTileKind"] = .init(variants: variants)
            } else { state.controls[hand ? "handTileKind" : "deckTileKind"] = .init(issue: unavailable) }
            if hand, let zone {
                for (input, action, catalog, isSpirit) in [
                    ("handTileSpirit", "setHandTileSpirit", zone.spirits ?? [], true),
                    ("handTileVariant", "setHandTileVariant", zone.variants ?? [], false)
                ] {
                    let list = isSpirit ? "mahjong-hand-spirits" : "mahjong-hand-variants"
                    let available = admitted && zone.attachmentsAvailable == true
                    let known = ([Int32(0)] + catalog).compactMap { id -> WorkbenchState.Choice? in
                        guard let names = attachmentName(id) else { return nil }
                        return .init(id: String(id), names: names)
                    }
                    var lists = state.lists ?? [:]
                    lists[list] = known; state.lists = lists
                    let variants: [String: WorkbenchState.InputVariant] = Dictionary(uniqueKeysWithValues: zone.rows.indices.compactMap { i in
                        guard let choice = zone.selection(i), let current = isSpirit ? zone.rows[i].spirit : zone.rows[i].variant,
                            known.contains(where: { $0.id == String(current) }) else { return nil }
                        return (choice, .init(value: .string(String(current)), list: list))
                    })
                    let allowed = available ? choices.map(\.id).filter { variants[$0] != nil } : []
                    state.controls[input] = .init(issue: allowed.isEmpty ? unavailable : nil, variants: variants)
                    state.controls[action] = .init(issue: allowed.isEmpty ? unavailable : nil,
                        binding: allowed.isEmpty ? nil : ownerBinding, allowedSubjects: allowed)
                }
            } else if hand {
                for id in ["handTileSpirit", "handTileVariant", "setHandTileSpirit", "setHandTileVariant"] {
                    state.controls[id] = .init(issue: unavailable)
                }
            }
            if hand {
                let removeAllowed = admitted && zone?.removeHandAvailable == true ? choices.map(\.id) : []
                state.controls["removeHandTile"] = .init(issue: removeAllowed.isEmpty ? unavailable : nil,
                    binding: removeAllowed.isEmpty ? nil : ownerBinding, allowedSubjects: removeAllowed)
                let addChoices = zone?.faces.map { faceChoice($0) } ??
                    (Int32(1)...34).map { faceChoice($0, browse: true) }
                let addReady = admitted && zone?.addHandAvailable == true && !addChoices.isEmpty
                var addBinding = ownerBinding
                if let zone { addBinding?["tileVersion"] = .integer(Int64(zone.version)) }
                state.controls["addHandTileChoice"] = .init(issue: addChoices.isEmpty ? unavailable : nil, choices: addChoices,
                    selected: zone == nil ? nil : addChoices.first.map { .string($0.id) })
                state.controls["addHandTile"] = .init(issue: addReady ? nil : unavailable, binding: addReady ? addBinding : nil)
            } else {
                let addChoices = zone?.faces.map { faceChoice($0) } ??
                    (Int32(1)...34).map { faceChoice($0, browse: true) }
                let addReady = admitted && zone.map { $0.rows.count < 512 } == true && !addChoices.isEmpty
                var addBinding = ownerBinding
                if let zone { addBinding?["tileVersion"] = .integer(Int64(zone.version)) }
                state.controls["addDeckTileChoice"] = .init(issue: addChoices.isEmpty ? unavailable : nil, choices: addChoices,
                    selected: zone == nil ? nil : addChoices.first.map { .string($0.id) })
                state.controls["addDeckTile"] = .init(issue: addReady ? nil : unavailable, binding: addReady ? addBinding : nil)
            }
        }
    }
}
