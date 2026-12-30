import Foundation

/// Physical container identities are observations, not catalog choices or
/// mutation authority. Distinct physical items may have the same catalog ID.
enum DemonicMahjongInventory {
    struct Item: Decodable {
        let instance: Int32
        let id: Int32
        let level: Int32?
        let nameTerm: String?
    }

    struct Items: Decodable {
        let version: Int32
        let items: [Item]

        func consistent(count: Int32?) -> Bool {
            count == Int32(exactly: items.count) &&
                items.allSatisfy { $0.instance != 0 } &&
                Set(items.map(\.instance)).count == items.count
        }
    }

    struct Status: Decodable {
        enum Owner: String, Decodable { case present, absent, unknown }
        let ownerObservation: Owner
        let sceneInstance, playerInstance: Int32?
        let spiritContainerInstance, relicContainerInstance, offeringContainerInstance: Int32?
        let spiritSlots, savedSpiritSlots, offeringSlots, spiritStorageSlots: Int32?
        let spiritCount, relicCount, offeringCount: Int32?
        let spiritOwner: String?
        let spiritItems, relicItems, offeringItems: Items?

        var consistent: Bool {
            let ids = [sceneInstance, playerInstance, spiritContainerInstance, relicContainerInstance,
                       offeringContainerInstance]
            let counts = [spiritSlots, savedSpiritSlots, offeringSlots, spiritStorageSlots,
                          spiritCount, relicCount, offeringCount]
            return (ownerObservation == .present) == (sceneInstance != nil) &&
                ids.compactMap { $0 }.allSatisfy { $0 != 0 } &&
                counts.compactMap { $0 }.allSatisfy { $0 >= 0 } &&
                (playerInstance == nil || sceneInstance != nil) &&
                (ids.dropFirst(2).allSatisfy { $0 == nil } || playerInstance != nil) &&
                ([savedSpiritSlots, offeringSlots, spiritStorageSlots].allSatisfy { $0 == nil } || playerInstance != nil) &&
                ((spiritSlots == nil && spiritCount == nil) || spiritContainerInstance != nil) &&
                (relicCount == nil || relicContainerInstance != nil) &&
                (offeringCount == nil || offeringContainerInstance != nil) &&
                (spiritOwner.map { token in
                    DemonicMahjongProgression.validToken(token) && spiritContainerInstance != nil && spiritCount != nil
                } ?? true) &&
                (spiritItems?.consistent(count: spiritCount) ?? true) &&
                (relicItems?.consistent(count: relicCount) ?? true) &&
                (offeringItems?.consistent(count: offeringCount) ?? true)
        }
    }

    struct RemoveSpiritRequest {
        let owner: String
        let version, instance, id, beforeCount: Int32

        init(_ params: BackendFields) throws {
            guard Set(params.keys) == ["instance", "spiritOwner"],
                  case .string(let token) = params["instance"], case .string(let owner) = params["spiritOwner"] else {
                throw WorkerFailure.invalid("Invalid owned figurine selection")
            }
            let parts = token.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 5, DemonicMahjongProgression.validToken(owner), parts[0] == owner,
                  let version = Int32(parts[1]), let instance = Int32(parts[2]), instance != 0,
                  let id = Int32(parts[3]), let beforeCount = Int32(parts[4]), beforeCount > 0 else {
                throw WorkerFailure.invalid("Invalid owned figurine selection")
            }
            self.owner = String(parts[0])
            self.version = version
            self.instance = instance
            self.id = id
            self.beforeCount = beforeCount
            guard token == selectionToken else { throw WorkerFailure.invalid("Invalid figurine selection encoding") }
        }

        var selection: String { "\(version):\(instance):\(id):\(beforeCount)" }
        var selectionToken: String { "\(owner):\(selection)" }
        var packet: String { "remove_spirit:\(selectionToken)" }

        func admits(_ status: Status?) -> Bool {
            guard let status, status.consistent, status.ownerObservation == .present,
                  status.spiritOwner == owner, status.spiritCount == beforeCount,
                  let rows = status.spiritItems, rows.version == version else { return false }
            return rows.items.contains { $0.instance == instance && $0.id == id }
        }
        func confirms(command: String, echoedOwner: String, echoedSelection: String,
                      requested: Int32, actual: Int32?, status: Status?) -> Bool {
            guard command == "remove_spirit", echoedOwner == owner, echoedSelection == selection,
                  requested == instance, actual == instance,
                  let status, status.consistent, status.ownerObservation == .present,
                  status.spiritOwner == owner, status.spiritCount == beforeCount - 1,
                  let rows = status.spiritItems else { return false }
            // The exact post-action rows are required, not only a count.
            return rows.version != version && !rows.items.contains { $0.instance == instance }
        }
    }

    typealias NameTerms = [String: [String: String]]

    /// Exact in-game names can include a trailing level in their localization
    /// term. Only strip it when both languages agree on that concrete level;
    /// Core shows the resulting detail muted beside the name.
    static func catalogChoice(id:String,names:[String:String],detail:[WorkbenchState.Text]=[],
                              browse:Bool=false) -> WorkbenchState.Choice {
        func split(_ label:String?) -> (String,Int)? {
            guard let label,let range=label.range(of:#"(?i)\s+lv\.\s*[0-9]+$"#,options:.regularExpression),
                  let level=Int(label[range].filter(\.isNumber)) else{return nil}
            return (String(label[..<range.lowerBound]),level)
        }
        var labels=names,details=detail
        if let en=split(names["en"]),let zh=split(names["zh-CN"]),en.1==zh.1 {
            labels=["en":en.0,"zh-CN":zh.0]
            details.insert(.init("demonicMahjong.choice.level",arguments:[String(en.1)]),at:0)
        }
        return .init(id:id,names:labels,detail:details.isEmpty ? nil:details,
            enabled:browse ? false:nil,browsable:browse ? true:nil)
    }

    /// Build-static catalog labels can be browsed without a current game
    /// owner. Their IDs cannot be sent as any native acquisition selection.
    static func browseChoice(id:String,names:[String:String]) -> WorkbenchState.Choice? {
        guard let en=names["en"],let zh=names["zh-CN"],!en.isEmpty,!zh.isEmpty else {return nil}
        return catalogChoice(id:"catalog:"+id,names:["en":en,"zh-CN":zh],
            detail:[.init("demonicMahjong.issue.catalogBrowse")],browse:true)
    }

    private static func displayNames(_ item: Item, category: String, index: Int,
                                     catalog: NameTerms) -> [String: String]? {
        guard let term = item.nameTerm, term.hasPrefix("\(category)/Individual/\(item.id)_"),
              let translation = catalog[term], let en = translation["en"], !en.isEmpty,
              let zh = translation["zh-CN"], !zh.isEmpty else { return nil }
        return ["en": "\(index + 1) · \(en)", "zh-CN": "\(index + 1) · \(zh)"]
    }

    static func project(_ state: inout WorkbenchState, status: Status?, writable: Bool = false,
                        names: NameTerms = [:]) {
        let current = state.connected && status?.consistent == true && status?.ownerObservation == .present ? status : nil
        // Capacity observations remain read-only until a native operation
        // changes both gameplay capacity and the correct current saved owner.
        for (id, value) in [("spiritSlots", current?.spiritSlots),
                            ("offeringSlots", current?.offeringSlots),
                            ("spiritStorageSlots", current?.spiritStorageSlots)] {
            state.controls[id] = .init(value: value.map { .integer(Int64($0)) }, issue: .init("demonicMahjong.issue.matchUnavailable"))
        }
        // Only exact real payload names can authorize a management choice.
        // The same native catalog ID at two physical slots remains two choices.
        var choices: [WorkbenchState.Choice] = []
        var allowed: [String] = []
        if let current, let list = current.spiritItems, let count = current.spiritCount {
            for (index, item) in list.items.enumerated() {
                let selection = current.spiritOwner.map { "\($0):\(list.version):\(item.instance):\(item.id):\(count)" }
                    ?? "observed:\(item.instance)"
                guard let labels = displayNames(item, category: "LingYong", index: index, catalog: names) else { continue }
                choices.append(catalogChoice(id:selection,names:labels))
                if writable, current.spiritOwner != nil { allowed.append(selection) }
            }
        }
        let unavailable = WorkbenchState.Text("demonicMahjong.issue.matchUnavailable")
        if !choices.isEmpty {
            state.controls["spiritInstance"] = .init(choices: choices, selected: .string(choices[0].id),
                selectionOwner: current?.spiritOwner.map { ["spiritOwner": .string($0)] })
        } else {
            state.controls["spiritInstance"] = .init(issue: unavailable, choices: [])
        }
        let bound = allowed.isEmpty ? nil : current?.spiritOwner.map { ["spiritOwner": BackendValue.string($0)] }
        state.controls["removeSpirit"] = .init(issue: allowed.isEmpty ? unavailable : nil, binding: bound, allowedSubjects: allowed)
        // Other current inventory can be inspected without conferring an
        // acquisition or mutation grant. Physical IDs remain distinct.
        for (input, category, rows) in [
            ("relicInstance", "Relic", current?.relicItems),
            ("offeringInstance", "Offering", current?.offeringItems),
        ] {
            let observed: [WorkbenchState.Choice] = rows?.items.enumerated().compactMap { index, item in
                displayNames(item, category: category, index: index, catalog: names).map {
                    catalogChoice(id:String(item.instance),names:$0)
                }
            } ?? []
            state.controls[input] = .init(issue: observed.isEmpty ? unavailable : nil, choices: observed,
                selected: observed.first.map { .string($0.id) })
        }

    }
}
