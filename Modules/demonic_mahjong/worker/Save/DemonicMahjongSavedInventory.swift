import Foundation

/// Exact stopped-save inventory fields from the shipped Unity prefab arrays,
/// not an arbitrary enumeration of item or level IDs.
enum DemonicMahjongSavedInventory {
    struct Catalog: Decodable {
        let capacity: [String: Int]
        let offeringLevels: [String: [String]]
    }
    struct Entry {
        enum Kind {
            case capacity(String)
            case offering(index: Int, id: Int, terms: [String])
        }
        let slot: Int
        let bounds: ClosedRange<Int>
        let kind: Kind

        var id: String {
            switch kind {
            case .capacity(let field): "runCapacity:" + field
            case .offering(let index, let id, _): "offering:\(index):\(id):level"
            }
        }
        var owner: String {
            switch kind {
            case .capacity: "runCapacity"
            case .offering(let index, let id, _): "offering:\(index):\(id)"
            }
        }
        // OfferingDisplay.Init takes the physical zero-based array index;
        // presentation is the player's ordinary one-based level.
        var offset: Int {
            if case .offering = kind { return 1 }
            return 0
        }
        func titleKey() -> String {
            if case .capacity(let field) = kind { return "demonicMahjong.control." + field }
            return "demonicMahjong.saveEditor.offeringLevel"
        }
        func ownerName(raw: Int, language: String, names: DemonicMahjongInventory.NameTerms) -> String {
            switch kind {
            case .capacity:
                return BackendFiles.localizedText("demonicMahjong.saveEditor.runInventory", language)
            case .offering(let index, let id, let terms):
                let label = terms.indices.contains(raw) ? names[terms[raw]]?[language] : nil
                let name = label ?? BackendFiles.localizedText("demonicMahjong.saveEditor.offeringID", language, [String(id)])
                return "\(index + 1) · \(name)"
            }
        }
    }

    static func entries(root: SaveObject, storage: LosslessJSONScalars, catalog: Catalog?) -> [Entry] {
        guard let catalog, let active = root["MapHasUncompletedGame"] as? Int,
              saveBool(storage[active]) == true else { return [] }
        func value(_ index: Int) -> Int? { BackendFiles.integer(storage[index]) }
        func countFigurines(_ key: String) -> Int? {
            guard let slots = root[key] as? [Int] else { return nil }
            let ids = slots.compactMap(value)
            guard ids.count == slots.count else { return nil }
            // Exact native GetCurLingYongCount/GetCur...Repository predicate
            // counts IDs below 10000; special figurines do not consume slots.
            return ids.filter { $0 < 10000 }.count
        }
        func noPendingRemoval(_ key: String) -> Bool {
            guard let slot = root[key] as? Int else { return false }
            return storage[slot] == nil && storage.wideInteger(slot) == nil
        }
        var result: [Entry] = []
        func capacity(_ field: String, _ key: String, occupied: Int?) {
            guard let occupied, let cap = catalog.capacity[field],
                  let slot = root[key] as? Int, let current = value(slot), current >= 1,
                  max(1, occupied) <= cap else { return }
            result.append(.init(slot: slot, bounds: max(1, occupied)...cap, kind: .capacity(field)))
        }
        if noPendingRemoval("XiaoChouSlotNeedRemove") {
            capacity("spiritSlots", "LingYongSlotNum", occupied: countFigurines("AllXcp"))
        }
        capacity("spiritStorageSlots", "XiaoChouRepositorySlot", occupied: countFigurines("AllXcpRepository"))

        if let offerings = root["AllOffering"] as? [SaveObject] {
            var validCount = true
            for (index, record) in offerings.enumerated() {
                guard let idSlot = record["OfferingID"] as? Int, let id = value(idSlot),
                      let slot = record["Level"] as? Int, let level = value(slot), level >= 0 else {
                    validCount = false; continue
                }
                guard let levels = catalog.offeringLevels[String(id)], levels.indices.contains(level),
                      levels.count > 1 else { continue }
                result.append(.init(slot: slot, bounds: 1...levels.count,
                                    kind: .offering(index: index, id: id, terms: levels)))
            }
            if validCount && noPendingRemoval("OfferingSlotNeedRemove") {
                capacity("offeringSlots", "OfferingSlot", occupied: offerings.count)
            }
        }
        return result
    }
}
