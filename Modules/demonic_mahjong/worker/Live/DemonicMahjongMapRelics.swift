import Foundation

enum DemonicMahjongMapRelics {
    typealias IDTerms = [String: String]

    struct Status: Decodable {
        let owner: String
        let version: Int32
        let owned: [Int32]
        let eligible: [Int32]?
        let canAdd: Bool
        var consistent: Bool {
            DemonicMahjongMatch.validOwner(owner) && owned.count <= 512 && owned.allSatisfy { $0 > 0 } &&
                (eligible.map { $0.count <= 512 && Set($0).count == $0.count && $0.allSatisfy { $0 > 0 } } ?? true)
        }
        var binding: BackendFields {
            ["mapRelicOwner": .string(owner), "mapRelicVersion": .integer(Int64(version)),
             "mapRelicOwned": .array(owned.map { .integer(Int64($0)) })]
        }
        func subject(_ index: Int) -> String { "\(version):\(index):\(owned[index])" }
    }

    enum Operation: String, Codable { case add, remove, replace }
    struct Request: Codable {
        let operation: Operation
        let owner: String
        let version: Int32
        let owned: [Int32]
        let index: Int
        let newId: Int32
        var oldId: Int32 { index >= 0 ? owned[index] : 0 }
        var selection: String { "\(version):\(index):\(oldId):\(newId):\(owned.count)" }
        var packet: String { "map_relic:\(owner):\(selection)" }

        init(_ params: BackendFields) throws {
            guard case .string(let action) = params["operation"], let operation = Operation(rawValue: action),
                  case .string(let owner) = params["mapRelicOwner"], DemonicMahjongMatch.validOwner(owner),
                  let rawVersion = params["mapRelicVersion"]?.number, let version = Int32(exactly: rawVersion),
                  case .array(let values) = params["mapRelicOwned"], values.count <= 512 else {
                throw WorkerFailure.invalid("Invalid map Relic owner.")
            }
            let owned = values.compactMap { $0.number.flatMap(Int32.init(exactly:)) }
            guard owned.count == values.count, owned.allSatisfy({ $0 > 0 }) else {
                throw WorkerFailure.invalid("Invalid owned Relic list.")
            }
            let keys: Set<String> = ["operation", "mapRelicOwner", "mapRelicVersion", "mapRelicOwned"]
            let index: Int
            if operation == .add {
                guard Set(params.keys) == keys.union(["id"]) else { throw WorkerFailure.invalid("Invalid Relic acquisition.") }
                index = -1
            } else {
                guard Set(params.keys) == keys.union(operation == .replace ? ["instance", "replacement"] : ["instance"]),
                      case .string(let selection) = params["instance"] else {
                    throw WorkerFailure.invalid("Invalid owned Relic selection.")
                }
                let fields = selection.split(separator: ":", omittingEmptySubsequences: false)
                guard fields.count == 3, Int32(fields[0]) == version, let row = Int(fields[1]),
                      owned.indices.contains(row), Int32(fields[2]) == owned[row] else {
                    throw WorkerFailure.invalid("Stale owned Relic selection.")
                }
                index = row
            }
            let newId: Int32
            if operation == .remove { newId = 0 }
            else {
                guard case .string(let text) = params[operation == .add ? "id" : "replacement"],
                      let id = Int32(text), id > 0, index < 0 || id != owned[index] else {
                    throw WorkerFailure.invalid("Invalid Relic target.")
                }
                newId = id
            }
            self.operation = operation; self.owner = owner; self.version = version
            self.owned = owned; self.index = index; self.newId = newId
        }

        var valid: Bool {
            DemonicMahjongMatch.validOwner(owner) && owned.count <= 512 && owned.allSatisfy { $0 > 0 } &&
                (operation == .add ? index == -1 && newId > 0 :
                    owned.indices.contains(index) && (operation == .remove ? newId == 0 : newId > 0 && newId != owned[index]))
        }
        func admits(_ status: Status?) -> Bool {
            guard valid, let status, status.consistent, status.owner == owner, status.version == version,
                  status.owned == owned else { return false }
            if operation == .add && !status.canAdd { return false }
            return newId == 0 || status.eligible?.contains(newId) == true
        }
        func confirms(_ status: Status?) -> Bool {
            guard let status, status.consistent, status.owner == owner, status.version != version else { return false }
            var expected = owned
            if index >= 0 { expected.remove(at: index) }
            if newId > 0 { expected.append(newId) } // native ReplaceRelic is RemoveRelicByIndex + AddRelicSaveData
            return status.owned == expected
        }
        private struct NativeReceipt: Decodable {
            let command, owner, selection: String
            let requested, actual: Int32?
            let status: DemonicMahjongNativeStatus
        }
        func mutation() throws -> DemonicMahjongMutation {
            guard valid else { throw WorkerFailure.invalid("Invalid Relic recovery context.") }
            return .init(method: "map_relic", packet: Data(packet.utf8), proofContext: try JSONEncoder().encode(self),
                definiteRefusals: [-20: WorkerFailure("stale_action", "demonicMahjong.issue.matchUnavailable")],
                admits: { $0.runtimeReady && admits($0.mapRelics) }, decode: { data in
                    guard let receipt = try? JSONDecoder().decode(NativeReceipt.self, from: data),
                          receipt.command == "map_relic", receipt.owner == owner, receipt.selection == selection,
                          receipt.requested == newId, receipt.actual == newId, receipt.status.consistent,
                          receipt.status.runtimeReady, confirms(receipt.status.mapRelics) else { return nil }
                    return .init(status: receipt.status, proof: ["owner": owner, "selection": selection,
                        "requested": Int(newId), "actual": Int(newId)])
                })
        }
    }

    static func project(_ state: inout WorkbenchState, status: Status?, writable: Bool,
                        names: DemonicMahjongInventory.NameTerms, idTerms: IDTerms) {
        let unavailable = WorkbenchState.Text("demonicMahjong.issue.matchUnavailable")
        guard state.connected, let status, status.consistent else {
            let catalog = idTerms.keys.sorted().compactMap { id -> WorkbenchState.Choice? in
                guard let term=idTerms[id],let labels=names[term] else{return nil}
                return DemonicMahjongInventory.browseChoice(id:id,names:labels)
            }
            state.controls["acquireRelicChoice"] = .init(issue:catalog.isEmpty ? unavailable:nil,choices:catalog)
            state.controls["acquireRelic"] = .init(issue: unavailable)
            state.controls["replaceRelic"] = .init(issue: unavailable)
            state.controls["relicReplacement"] = .init(issue: unavailable)
            state.controls["removeRelic"] = .init(issue: unavailable)
            return
        }
        func labels(_ id: Int32, index: Int? = nil) -> [String: String]? {
            guard let term = idTerms[String(id)], let localized = names[term],
                  let en = localized["en"], let zh = localized["zh-CN"], !en.isEmpty, !zh.isEmpty else { return nil }
            guard let index else { return ["en": en, "zh-CN": zh] }
            return ["en": "\(index + 1) · \(en)", "zh-CN": "\(index + 1) · \(zh)"]
        }
        let rows: [WorkbenchState.Choice] = status.owned.indices.compactMap { index in
            labels(status.owned[index], index: index).map { .init(id: status.subject(index), names: $0) }
        }
        let catalog: [WorkbenchState.Choice] = (status.eligible ?? []).compactMap { id in
            labels(id).map { .init(id: String(id), names: $0) }
        }
        let binding = status.binding
        let ownedBinding = writable && !rows.isEmpty ? binding : nil
        state.controls["relicInstance"] = .init(issue: rows.isEmpty ? unavailable : nil, choices: rows,
            selected: rows.first.map { .string($0.id) }, selectionOwner: binding)
        state.controls["removeRelic"] = .init(issue: ownedBinding == nil ? unavailable : nil,
            binding: ownedBinding, allowedSubjects: ownedBinding == nil ? [] : rows.map(\.id))
        var variants = [String: WorkbenchState.InputVariant]()
        var replaceSubjects = [String]()
        let admitted = Set(rows.map(\.id))
        for index in status.owned.indices {
            let subject = status.subject(index)
            guard admitted.contains(subject) else { continue }
            let options = catalog.filter { $0.id != String(status.owned[index]) }
            variants[subject] = .init(selected: options.first.map { .string($0.id) }, choices: options,
                issue: options.isEmpty ? unavailable : nil)
            if !options.isEmpty { replaceSubjects.append(subject) }
        }
        let replaceBinding = writable && !replaceSubjects.isEmpty ? binding : nil
        state.controls["relicReplacement"] = .init(issue: variants.isEmpty ? unavailable : nil, variants: variants)
        state.controls["replaceRelic"] = .init(issue: replaceBinding == nil ? unavailable : nil,
            binding: replaceBinding, allowedSubjects: replaceBinding == nil ? [] : replaceSubjects)
        let addBinding = writable && status.canAdd && !catalog.isEmpty ? binding : nil
        state.controls["acquireRelicChoice"] = .init(issue: catalog.isEmpty ? unavailable : nil, choices: catalog,
            selected: catalog.first.map { .string($0.id) }, selectionOwner: binding)
        state.controls["acquireRelic"] = .init(issue: addBinding == nil ? unavailable : nil, binding: addBinding)
    }
}
