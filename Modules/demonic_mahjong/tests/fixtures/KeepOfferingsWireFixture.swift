import Foundation

enum KeepOfferingsWireFixture {
    private struct Failure: Error { let message: String }
    private static func check(_ condition: Bool, _ description: String) throws {
        guard condition else { throw Failure(message: description) }
    }

    static func run() throws {
        let owner = "0123456789abcdef0123456789abcdef"
        let replacement = "fedcba9876543210fedcba9876543210"
        let neutral = String(repeating: "0", count: 32)
        func bytes(_ object: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: object) }
        let available: [String: Any] = [
            "command": "status", "runtimeReady": true, "managerObservation": "present", "managerInstance": -1,
            "globalObservation": "absent", "saveObservation": "present", "saveSlot": 0,
            "hasSaver": true, "currencyWritable": false, "keepOfferingOwner": owner,
            "keepOfferingAvailable": true, "keepOfferingEnabled": false, "keepOffering": false,
        ]
        let status = try JSONDecoder().decode(DemonicMahjongNativeStatus.self, from: bytes(available))
        let enable = try DemonicMahjongScopedToggle.Request(kind: .keepOfferings, params: ["offeringOwner": .string(owner), "enabled": .bool(true)]).mutation()
        try check(enable.admits(status) && String(decoding: enable.packet, as: UTF8.self) == "keep_offerings:\(owner):1",
                  "actual current ordinary tribute consumption owner")
        let stale = try DemonicMahjongScopedToggle.Request(kind: .keepOfferings, params: ["offeringOwner": .string(replacement), "enabled": .bool(true)]).mutation()
        try check(!stale.admits(status), "new save/physical container cannot use prior guard authority")
        var rejected = false
        do { _ = try DemonicMahjongScopedToggle.Request(kind: .keepOfferings, params: ["offeringOwner": .string(neutral), "enabled": .bool(true)]) }
        catch { rejected = true }
        try check(rejected, "neutral release token cannot activate")

        let active = available.merging(["keepOfferingEnabled": true, "keepOffering": true]) { _, new in new }
        let receipt: [String: Any] = ["command": "keep_offerings", "owner": owner, "requested": 1,
                                      "actual": 1, "status": active]
        try check(enable.decode(try bytes(receipt)) != nil, "confirmed actual ordinary consumption guard")
        let staleReceipt = receipt.merging(["status": active.merging(["keepOfferingOwner": replacement]) { _, new in new }]) { _, new in new }
        try check(enable.decode(try bytes(staleReceipt)) == nil, "no confirmation with different fresh owner")
        try check(enable.decode(try bytes(receipt.merging(["status": available]) { _, new in new })) == nil,
                  "stored/requested guard is not actual enable")
        let recovered = try DemonicMahjongScopedToggle.Request.recoveryExpectation(method: enable.method, context: enable.proofContext)
        try check(recovered?.decode(try bytes(receipt)) != nil, "recover original exact guard operation")

        let dormant = active.merging(["keepOfferingAvailable": false, "keepOfferingOwner": NSNull(),
                                     "keepOffering": NSNull()]) { _, new in new }
        let dormantStatus = try JSONDecoder().decode(DemonicMahjongNativeStatus.self, from: bytes(dormant))
        var page = WorkbenchState(connected: true, controls: [:])
        DemonicMahjongScopedToggle.project(&page, status: dormantStatus, writable: true)
        try check(page.controls["keepOfferings"]?.value == .bool(true) &&
                  page.controls["keepOfferings"]?.active == nil &&
                  page.controls["keepOfferings"]?.binding == ["offeringOwner": .string(neutral)],
                  "dormant ordinary tribute guard can still be released without active claim")
        let off = try DemonicMahjongScopedToggle.Request(kind: .keepOfferings, params: ["offeringOwner": .string(neutral), "enabled": .bool(false)]).mutation()
        let disabled = dormant.merging(["keepOfferingEnabled": false]) { _, new in new }
        let offReceipt: [String: Any] = ["command": "keep_offerings", "owner": neutral, "requested": 0,
                                         "actual": 0, "status": disabled]
        try check(off.admits(dormantStatus) && off.decode(try bytes(offReceipt)) != nil,
                  "exact no-scene OFF release")
        let meta = available.merging(["profileOwner": owner,
            "currencies": ["lowTokenCount": 9, "premiumTokenCount": 7],
            "freeMetaOwner": owner, "freeMetaAvailable": true,
            "freeMetaEnabled": false, "freeMeta": false]) { _, new in new }
        let metaStatus = try JSONDecoder().decode(DemonicMahjongNativeStatus.self, from: bytes(meta))
        let metaEdit = try DemonicMahjongScopedToggle.Request(kind: .freeMeta,
            params: ["profileOwner": .string(owner), "enabled": .bool(true)]).mutation()
        try check(metaEdit.admits(metaStatus) && String(decoding: metaEdit.packet, as: UTF8.self) == "free_meta:\(owner):1",
                  "exact local profile scope remains distinct from ordinary match tributes")
        let wrongProfile = try JSONDecoder().decode(DemonicMahjongNativeStatus.self,
            from: bytes(meta.merging(["profileOwner": replacement]) { _, new in new }))
        try check(!metaEdit.admits(wrongProfile), "meta guard cannot cross a different profile")
        let metaActive = meta.merging(["freeMetaEnabled": true, "freeMeta": true]) { _, new in new }
        let metaReceipt: [String: Any] = ["command": "free_meta", "owner": owner, "requested": 1,
                                          "actual": 1, "status": metaActive]
        try check(metaEdit.decode(try bytes(metaReceipt)) != nil && enable.decode(try bytes(metaReceipt)) == nil,
                "native meta receipt proves only its own consumption domain")
        try check(DemonicMahjongScopedToggle.Request.recoveryExpectation(method: "keep_offerings", context: metaEdit.proofContext) == nil,
                  "historical request context cannot switch consumption domains")
        print("demonic_mahjong_keep_offering_wire_ok")
        let gold = available.merging(["goldGuardOwner": owner,
            "goldGuardAvailable": true, "goldGuardEnabled": false, "goldGuard": false]) { _, new in new }
        let goldStatus = try JSONDecoder().decode(DemonicMahjongNativeStatus.self, from: bytes(gold))
        let goldEdit = try DemonicMahjongScopedToggle.Request(kind: .infiniteGold,
            params: ["goldOwner": .string(owner), "enabled": .bool(true)]).mutation()
        try check(goldEdit.admits(goldStatus) && String(decoding: goldEdit.packet, as: UTF8.self) == "gold_guard:\(owner):1",
                  "exact native map coin debit scope")
        let goldActive = gold.merging(["goldGuardEnabled": true, "goldGuard": true]) { _, new in new }
        let goldReceipt: [String: Any] = ["command": "gold_guard", "owner": owner, "requested": 1,
                                          "actual": 1, "status": goldActive]
        try check(goldEdit.decode(try bytes(goldReceipt)) != nil && metaEdit.decode(try bytes(goldReceipt)) == nil,
                  "gold and profile cost guards have separate receipts and owners")
        let goldStale = try JSONDecoder().decode(DemonicMahjongNativeStatus.self,
            from: bytes(gold.merging(["goldGuardOwner": replacement]) { _, new in new }))
        try check(!goldEdit.admits(goldStale), "old run owner cannot activate a new run's debit hook")
        print("demonic_mahjong_free_meta_wire_ok")
        print("demonic_mahjong_gold_guard_wire_ok")
    }
}
