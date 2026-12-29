import Foundation

/// Physical container identities are observations, not catalog choices or
/// mutation authority. Distinct physical items may have the same catalog ID.
enum DemonicMahjongInventory {
    struct Item: Decodable {
        let instance: Int32
        let id: Int32
        let level: Int32?
    }

    struct Items: Decodable {
        let version: Int32
        let items: [Item]

        func consistent(count: Int32?) -> Bool {
            count == Int32(exactly: items.count) &&
                items.allSatisfy { $0.instance != 0 && ($0.level.map { $0 >= 0 } ?? true) } &&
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
                (spiritItems?.consistent(count: spiritCount) ?? true) &&
                (relicItems?.consistent(count: relicCount) ?? true) &&
                (offeringItems?.consistent(count: offeringCount) ?? true)
        }
    }

    static func project(_ state: inout WorkbenchState, status: Status?) {
        guard state.connected, let status, status.consistent, status.ownerObservation == .present else { return }
        // Capacity observations remain read-only until a native operation
        // changes both gameplay capacity and the correct current saved owner.
        for (id, value) in [("spiritSlots", status.spiritSlots),
                            ("offeringSlots", status.offeringSlots),
                            ("spiritStorageSlots", status.spiritStorageSlots)] {
            guard let value else { continue }
            state.controls[id] = .init(value: .integer(Int64(value)), issue: .init("demonicMahjong.issue.planned"))
        }
    }
}
