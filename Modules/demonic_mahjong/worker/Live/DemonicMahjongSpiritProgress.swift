import Foundation

enum DemonicMahjongSpiritProgress {
    enum Kind: String, Codable { case growth = "spirit_growth", charge = "spirit_charge" }
    struct Row: Decodable {
        let instance, id: Int32
        let growthBits: UInt32?
        let charge, maximum: Int32?
        var kind: Kind? {
            if id == 112, let growthBits, Float(bitPattern: growthBits).isFinite,
               Float(bitPattern: growthBits).sign == .plus, charge == nil, maximum == nil { return .growth }
            if [140, 259].contains(id), growthBits == nil, let charge, let maximum,
               charge >= 0, charge <= maximum,
               (id != 259 || maximum == 3) { return .charge }
            return nil
        }
        var value: BackendValue? {
            switch kind {
            case .growth: .real(Double(Float(bitPattern: growthBits!)))
            case .charge: .integer(Int64(charge!))
            case nil: nil
            }
        }
    }
    struct Status: Decodable {
        let owner: String
        let version: Int32
        let rows: [Row]
        func consistent(inventory: DemonicMahjongInventory.Status?) -> Bool {
            guard let inventory, inventory.consistent, inventory.spiritOwner == owner,
                  let items = inventory.spiritItems, items.version == version,
                  rows.count <= items.items.count, Set(rows.map(\.instance)).count == rows.count else { return false }
            return rows.allSatisfy { row in
                row.kind != nil && items.items.filter { $0.id == row.id }.count == 1 &&
                    items.items.contains { $0.instance == row.instance && $0.id == row.id }
            }
        }
    }
    struct Request {
        let kind: Kind
        let physical: DemonicMahjongInventory.RemoveSpiritRequest
        let target: UInt32

        init(kind: Kind, params: BackendFields) throws {
            guard Set(params.keys) == ["instance", "spiritOwner", "value"],
                  case .string(let rawInstance) = params["instance"],
                  let amount = params["value"]?.number, amount.isFinite, amount >= 0 else {
                throw WorkerFailure.invalid("Invalid current figurine progress target")
            }
            let stripped = rawInstance.hasPrefix("matchSpirit:") ? String(rawInstance.dropFirst("matchSpirit:".count)) : rawInstance
            let physical = try DemonicMahjongInventory.RemoveSpiritRequest([
                "instance": .string(stripped), "spiritOwner": params["spiritOwner"]!])
            switch kind {
            case .growth:
                let native = Float(amount)
                guard native.isFinite, native.sign == .plus, amount == 0 || native != 0 else {
                    throw WorkerFailure.invalid("Invalid native growth value")
                }
                target = native.bitPattern
            case .charge:
                guard let value = Int32(exactly: amount) else { throw WorkerFailure.invalid("Invalid native charge value") }
                target = UInt32(value)
            }
            self.kind = kind; self.physical = physical
        }
        var packet: String { "spirit_progress:\(physical.selectionToken):\(kind == .growth ? 0 : 1):\(target)" }
        func admits(inventory: DemonicMahjongInventory.Status?, status: Status?) -> Bool {
            guard let status, status.consistent(inventory: inventory), physical.admits(inventory),
                  let row = status.rows.first(where: { $0.instance == physical.instance && $0.id == physical.id }),
                  row.kind == kind else { return false }
            if kind == .charge { return row.maximum.map { target <= UInt32($0) } == true }
            let requested = Float(bitPattern: target), current = Float(bitPattern: row.growthBits!)
            return (current + (requested - current)) == requested
        }
        func confirms(command: String, owner: String, selection: String, requested: UInt32, actual: UInt32?,
                      inventory: DemonicMahjongInventory.Status?, status: Status?) -> Bool {
            guard command == kind.rawValue, owner == physical.owner, selection == physical.selection,
                  requested == target, actual == target, admits(inventory: inventory, status: status),
                  let row = status?.rows.first(where: { $0.instance == physical.instance }) else { return false }
            return kind == .growth ? row.growthBits == target : row.charge.map(UInt32.init) == target
        }
    }
    static func project(_ state: inout WorkbenchState, inventory: DemonicMahjongInventory.Status?,
                        status: Status?, writable: Bool) {
        let unavailable = WorkbenchState.Text("demonicMahjong.issue.matchUnavailable")
        guard state.connected, let inventory, let status, status.consistent(inventory: inventory),
              let choices = state.controls["spiritInstance"]?.choices, let count = inventory.spiritCount else {
            for id in ["spiritGrowthInput", "spiritChargeInput", "setSpiritGrowth", "setSpiritCharge"] {
                state.controls[id] = .init(issue: unavailable)
            }
            return
        }
        let visible = Set(choices.map(\.id))
        let binding: BackendFields = ["spiritOwner": .string(status.owner)]
        for (kind, input, action) in [(Kind.growth, "spiritGrowthInput", "setSpiritGrowth"),
                                      (.charge, "spiritChargeInput", "setSpiritCharge")] {
            var variants = [String: WorkbenchState.InputVariant]()
            for row in status.rows where row.kind == kind {
                let physical = "\(status.owner):\(status.version):\(row.instance):\(row.id):\(count)"
                guard visible.contains(physical), let value = row.value else { continue }
                let maximum = kind == .growth ? BackendValue.real(Double(Float.greatestFiniteMagnitude)) : .integer(Int64(row.maximum!))
                variants[physical] = .init(value: value, minimum: .integer(0), ceiling: maximum, inputEnabled: writable)
            }
            let admitted = writable && !variants.isEmpty
            state.controls[input] = .init(issue: variants.isEmpty ? unavailable : nil, variants: variants)
            state.controls[action] = .init(issue: admitted ? nil : unavailable, binding: admitted ? binding : nil,
                                          allowedSubjects: admitted ? variants.keys.sorted() : [])
        }
    }
}
