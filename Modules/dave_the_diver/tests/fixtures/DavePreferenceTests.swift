import Foundation

enum SelectedWorkerCommand: String, CaseIterable {
    case disableAll, disconnect, setFeature, setGameSpeed, setLock, setMultiplier, setValue, status
    case setItemCount, waterCrops, ripenCrops, breedFish
}
struct WorkerFailure: Error {
    let code: String
    init(_ code: String, _ presentation: String) { self.code = code }
    static func invalid(_ detail: String) -> Self { Self("invalid_request", detail) }
}
enum DaveLive { static let unavailable = WorkerFailure.invalid("unavailable") }

import XCTest

final class FixtureContracts: XCTestCase {
    func testPreferencesAndSnapshot() async throws {
        try await MainActor.run {

            let path = try XCTUnwrap(ProcessInfo.processInfo.environment["MGT_XCTEST_SETTINGS"])
            let url = URL(fileURLWithPath: path)
            let legacy = VersionedDocumentStore(path: url, versions: 1...1)
            let previous = VersionedDocumentStore(path: url, versions: 1...2)
            let store = VersionedDocumentStore(path: url, versions: 1...6)
            // Do not round the integer native receipt to Float's shortest
            // scientific spelling. Continuous values retain the old display.
            XCTAssertEqual(DaveLive.displayedValue("rounds", Float(100_000_008)), 100_000_008)
            XCTAssertEqual(DaveLive.displayedValue("oxygenCapacity", Float(100_000_008)), 100_000_008)
            XCTAssertEqual(DaveLive.displayedValue("swimSpeed", Float(1.1)), 1.1)
            let empty = DavePreferences()
            let oldNames = ["ammo", "autoHarpoon", "damage", "freezeFish", "infiniteBattery", "infiniteDrones",
                            "infiniteItems", "infiniteTraps", "oxygen", "perfectCatch", "stealth", "weightless"]
            try legacy.save(["desired": oldNames, "desiredSpeed": Float(1.6)])
            let original = try Data(contentsOf: url)
            let first = try DavePreferences.load(store, trainer: "first")
            let untouched = try Data(contentsOf: url)
            XCTAssertTrue(first == empty && original == untouched)
            // Earlier versions had no locks (or gain rates). Keep their settings,
            // and write nothing until the next change.
            try previous.save(["trainer": "first", "desired": ["ammo", "weightless"], "desiredSpeed": Float(1.6)])
            let second = try Data(contentsOf: url)
            let migrated = try DavePreferences.load(store, trainer: "first")
            XCTAssertTrue(migrated.switches == ["ammo", "weightless"] && migrated.speed == Float(1.6))
            XCTAssertTrue(migrated.rates == ["moneyMultiplier": 2, "itemMultiplier": 2] && migrated.locks.isEmpty)
            let unread = try Data(contentsOf: url)
            XCTAssertTrue(unread == second)
            let v3 = VersionedDocumentStore(path: url, versions: 1...3)
            try v3.save([
                "trainer": "first", "desired": ["ammo"], "desiredSpeed": Float(1.5),
                "desiredRates": ["moneyMultiplier": Float(3), "itemMultiplier": Float(2)],
            ])
            let third = try Data(contentsOf: url)
            let migratedV3 = try DavePreferences.load(store, trainer: "first")
            XCTAssertTrue(migratedV3.switches == ["ammo"] && migratedV3.speed == Float(1.5))
            XCTAssertTrue(migratedV3.rates == ["moneyMultiplier": 3, "itemMultiplier": 2] && migratedV3.locks.isEmpty)
            XCTAssertTrue(try Data(contentsOf: url) == third)
            let stranger = try DavePreferences.load(store, trainer: "second")
            XCTAssertTrue(stranger == empty)
            let armed = try first.setting(.setFeature, ["feature": "perfectCatch", "enabled": true])!
            let freezing = try armed.setting(.setFeature, ["feature": "freezeFish", "enabled": true])!
            let speed = try freezing.setting(.setGameSpeed, ["value": 1.6])!
            let amount = try speed.setting(.setValue, ["field": "gold", "value": 888])
            let lock = try speed.setting(.setLock, ["field": "gold", "locked": true])
            XCTAssertTrue(amount == nil && lock == nil)
            let gain = try speed.setting(.setMultiplier, ["feature": "itemMultiplier", "value": 2.5])!
            XCTAssertTrue(gain.rates == ["moneyMultiplier": 2, "itemMultiplier": 2.5] && gain.switches == speed.switches)
            for value: Any in [0.99, 100.01, true, "2", NSNull()] {
                XCTAssertTrue((try? gain.setting(.setMultiplier, ["feature": "itemMultiplier", "value": value])) == nil)
            }
            XCTAssertTrue((try? gain.setting(.setMultiplier, ["feature": "perfectCatch", "value": 2])) == nil)
            try gain.save(store, trainer: "first")
            let kept = try DavePreferences.load(store, trainer: "first")
            XCTAssertTrue(kept == gain)
            let complete = try XCTUnwrap(store.load()).document
            for rates: Any in [["moneyMultiplier": 2], ["moneyMultiplier": 2, "itemMultiplier": 0.5], 2] {
                var damaged = complete
                damaged["desiredRates"] = rates
                try store.save(damaged)
                XCTAssertTrue((try? DavePreferences.load(store, trainer: "first")) == nil)
            }
            try speed.save(store, trainer: "first")
            let resumed = try DavePreferences.load(store, trainer: "first")
            let fresh = try DavePreferences.load(store, trainer: "second")
            XCTAssertTrue(speed == resumed && resumed.switches == ["perfectCatch", "freezeFish"])
            XCTAssertTrue(resumed.speed == Float(1.6) && fresh == empty)
            let reset = try resumed.setting(.disableAll, [:])!
            try reset.save(store, trainer: "first")
            let afterQuit = try DavePreferences.load(store, trainer: "first")
            XCTAssertTrue(afterQuit == empty)

            // V4 had no save-owner proof. Keep its ordinary settings, never its locks.
            let oldPath = url.appendingPathExtension("v4")
            let v4 = VersionedDocumentStore(path: oldPath, versions: 1...4)
            var legacyLocks = speed.payload
            legacyLocks["trainer"] = "first"
            legacyLocks["desiredLocks"] = ["gold": 333]
            try v4.save(legacyLocks)
            XCTAssertEqual(try DavePreferences.load(VersionedDocumentStore(path: oldPath, versions: 1...6), trainer: "first"), speed)
            let owner: UInt64 = 0xabcdefff_12345678
            let withLocks = try speed.withLock("gold", value: 4305, owner: owner).withLock("swimSpeed", value: 2.5, owner: owner)
            let editedLock = try XCTUnwrap(withLocks.updatingLockedValue("gold", value: 9000, owner: owner))
            XCTAssertTrue(editedLock.locks == ["gold": 9000, "swimSpeed": 2.5])
            try editedLock.save(store, trainer: "first")
            let loadedLocks = try DavePreferences.load(store, trainer: "first")
            XCTAssertTrue(loadedLocks == editedLock)
            XCTAssertEqual(loadedLocks.forSave(owner), editedLock)
            XCTAssertEqual(loadedLocks.forSave(owner + 1), speed)
            XCTAssertEqual(loadedLocks.forSave(0), editedLock) // A loading frame proves neither identity nor replacement.
            XCTAssertNil(loadedLocks.updatingLockedValue("gold", value: 999, owner: 0))
            XCTAssertNil(loadedLocks.updatingLockedValue("gold", value: 999, owner: owner + 1))
            XCTAssertThrowsError(try speed.withLock("gold", value: 333, owner: 0))
            let unlocked = try editedLock.withLock("swimSpeed", value: nil, owner: owner)
            XCTAssertTrue(unlocked.locks == ["gold": 9000])
            XCTAssertTrue((try unlocked.setting(.disableAll, [:])?.locks ?? ["bad": 1]).isEmpty)
            let ownedDoc = try XCTUnwrap(store.load()).document
            for badLocks: Any in [
                ["oxygenLevel": 40], ["gold": 1.5], ["gold": 10_000_000], ["swimSpeed": 0.05],
                ["gold": true], ["gold": "5"], 42,
            ] {
                var damaged = ownedDoc
                damaged["desiredLocks"] = badLocks
                try store.save(damaged)
                XCTAssertTrue((try? DavePreferences.load(store, trainer: "first")) == nil)
            }
            var unowned = ownedDoc
            unowned.removeValue(forKey: "lockOwner")
            try store.save(unowned)
            XCTAssertThrowsError(try DavePreferences.load(store, trainer: "first"))
            let lockPacket = DaveLive.settingsPacket(editedLock)
            XCTAssertTrue(lockPacket.frame.count == 20 + 12 + 2 * 4)
            XCTAssertTrue(lockPacket.extra.first == ((1 << 6) | (1 << 12)))

            XCTAssertEqual(Array(lockPacket.extra[1...2]), [0x12345678, 0xabcdefff])
            // Both old controls map to the same switch, without carrying
            // anything into another trainer session or rewriting on load.
            for names in [["infiniteBattery"], ["infiniteItems"], ["infiniteBattery", "infiniteItems"]] {
                let scenario = url.appendingPathExtension(names.joined(separator: "-"))
                let v5 = VersionedDocumentStore(path: scenario, versions: 1...5)
                let current = VersionedDocumentStore(path: scenario, versions: 1...6)
                var plan = empty.payload
                plan["trainer"] = "first"
                plan["desired"] = names
                try v5.save(plan)
                let originalPlan = try Data(contentsOf: scenario)
                let combined = try DavePreferences.load(current, trainer: "first")
                XCTAssertEqual(combined.switches, ["infiniteItems"])
                XCTAssertEqual(try DavePreferences.load(current, trainer: "second"), empty)
                XCTAssertEqual(try Data(contentsOf: scenario), originalPlan)
                try combined.save(current, trainer: "first")
                XCTAssertEqual(try current.load()?.version, 6)
                XCTAssertEqual(try current.load()?.document["desired"] as? [String], ["infiniteItems"])
            }
            var obsolete = empty.payload
            obsolete["trainer"] = "first"
            obsolete["desired"] = ["infiniteBattery"]
            try store.save(obsolete)
            XCTAssertThrowsError(try DavePreferences.load(store, trainer: "first"))
            let future = VersionedDocumentStore(path: url, versions: 1...7)
            try future.save(["desired": oldNames, "desiredSpeed": Float(2)])
            let before = try Data(contentsOf: url)
            do { _ = try DavePreferences.load(store, trainer: "first"); XCTFail("accepted future version") }
            catch BackendStorageError.unsupportedVersion(7) {}
            do { try empty.save(store, trainer: "second"); XCTFail("overwrote future version") }
            catch BackendStorageError.unsupportedVersion(7) {}
            let after = try Data(contentsOf: url)
            XCTAssertTrue(after == before)

            // Exercise the 32-bit feature mask and the boundary between outcome counters
            // and the amount slots. Unavailable controls cannot report completed work.
            let read = DaveLive.Packet()
            let mask = DaveLive.features["perfectCatch"]! | DaveLive.features["freezeFish"]!
            var observation: [UInt32] = read.echo + [1, mask, mask, 0, 4099, 0, 1, 1, 0, 0, 0, 0, mask, 2, 6]
            observation += [Float(1).bitPattern, Float(1).bitPattern, 0, 0, 0x12345678, 0xabcdefff]
            let metrics = observation.count, gold = metrics + 12, gameSpeed = metrics + 10
            XCTAssertTrue(metrics == 27)
            observation += Array(repeating: 0, count: 30)
            observation[metrics] = Float(54).bitPattern
            observation[metrics + 1] = Float(120).bitPattern
            observation[gold] = Float(4305).bitPattern
            let snap = try DaveLive.Snapshot(observation, request: read)
            var oldResident = observation
            oldResident[0] = 0xdb
            XCTAssertThrowsError(try DaveLive.Snapshot(oldResident, request: read))
            let portions = DaveLive.features["keepMenuPortions"]!
            var wrongRegion = observation
            wrongRegion[7] |= portions
            XCTAssertThrowsError(try DaveLive.Snapshot(wrongRegion, request: read))
            var tool = observation
            let unlimited = DaveLive.features["infiniteItems"]!
            for index in [7, 8, 18] { tool[index] |= unlimited }
            XCTAssertThrowsError(try DaveLive.Snapshot(tool, request: read))
            tool[10] |= 1 << 29
            tool[metrics + 29] = Float(1).bitPattern
            XCTAssertEqual(try DaveLive.Snapshot(tool, request: read).values["itemCount"], 1)
            tool[metrics + 29] = Float(1.5).bitPattern
            XCTAssertThrowsError(try DaveLive.Snapshot(tool, request: read))
            tool[metrics + 29] = Float(1).bitPattern
            tool[10] |= 1 << 27
            tool[metrics + 27] = Float(75).bitPattern
            XCTAssertThrowsError(try DaveLive.Snapshot(tool, request: read))
            tool[10] &= ~(1 << 29)
            tool[metrics + 29] = 0
            XCTAssertEqual(try DaveLive.Snapshot(tool, request: read).values["battery"], 75)
            tool[metrics + 27] = 0
            XCTAssertThrowsError(try DaveLive.Snapshot(tool, request: read))
            XCTAssertEqual(snap.saveToken, owner)
            XCTAssertTrue(snap.frozenFish == 2 && snap.removedStops == 6)
            XCTAssertTrue(snap.values["gold"] == 4305 && snap.values["oxygenLevel"] == 54)
            let current = try DaveLive.packet(.setValue, ["field": "gold", "value": 538, "generation": 1], observed: snap)
            XCTAssertTrue(current.value == 538)
            let currentLock = try DaveLive.packet(.setLock, ["field": "gold", "locked": true, "generation": 1], observed: snap)
            XCTAssertTrue(currentLock.enabled)
            // Reopen the on-disk settings as a replacement Worker would.
            // A proved refusal must leave both the old lock and unrelated
            // settings intact. A proved edit uses the observed save owner.
            let lockStore = VersionedDocumentStore(path: url.appendingPathExtension("locks"), versions: 1...6)
            let originalLocks = try speed.withLock("bei", value: 18, owner: owner)
            try originalLocks.save(lockStore, trainer: "first")
            func settleLock(_ packet: DaveLive.Packet, command: SelectedWorkerCommand,
                            accepted: Bool, locked: Bool, value: Float = 4305,
                            differentOwner: Bool = false) throws -> DavePreferences {
                var words = packet.echo + observation.dropFirst(packet.echo.count)
                words[6] = accepted ? 1 : 0
                words[15] = locked ? 1 << 12 : 0
                words[gold] = value.bitPattern
                if differentOwner { words[25] ^= 1 }
                let prior = try DavePreferences.load(lockStore, trainer: "first")
                let live = try DaveLive.Snapshot(words, request: packet)
                let proof = try XCTUnwrap(DaveLive.Snapshot.provenRetainedReply(
                    try JSONEncoder().encode(words), method: command.rawValue))
                let changed = try proof.snapshot.confirmedLocks(for: proof.packet, in: prior)
                XCTAssertEqual(try live.confirmedLocks(for: packet, in: prior), changed)
                if !accepted { XCTAssertNil(changed) }
                if let changed { try changed.save(lockStore, trainer: "first") }
                return try DavePreferences.load(lockStore, trainer: "first")
            }
            let unlock = try DaveLive.packet(.setLock, ["field": "gold", "locked": false, "generation": 1], observed: snap)
            XCTAssertEqual(try settleLock(currentLock, command: .setLock, accepted: false, locked: false), originalLocks)
            XCTAssertEqual(try settleLock(current, command: .setValue, accepted: true, locked: false, value: 538), originalLocks)
            let enabled = try originalLocks.withLock("gold", value: 4700, owner: owner)
            XCTAssertEqual(try settleLock(currentLock, command: .setLock, accepted: true, locked: true, value: 4700), enabled)
            XCTAssertEqual(try settleLock(unlock, command: .setLock, accepted: false, locked: true), enabled)
            XCTAssertEqual(try settleLock(current, command: .setValue, accepted: false, locked: true), enabled)
            XCTAssertEqual(try settleLock(current, command: .setValue, accepted: true, locked: true, value: 538,
                                          differentOwner: true), enabled)
            let edited = try enabled.withLock("gold", value: 538, owner: owner)
            XCTAssertEqual(try settleLock(current, command: .setValue, accepted: true, locked: true, value: 538), edited)
            XCTAssertEqual(try settleLock(unlock, command: .setLock, accepted: true, locked: false), originalLocks)

            var ownerUnknown = observation
            ownerUnknown[25] = 0
            ownerUnknown[26] = 0
            let noSave = try DaveLive.Snapshot(ownerUnknown, request: read)
            XCTAssertThrowsError(try DaveLive.packet(.setLock, ["field": "gold", "locked": true, "generation": 1], observed: noSave))
            var restored = lockPacket.echo + observation.dropFirst(lockPacket.echo.count)
            restored[15] = 1 << 12
            XCTAssertEqual(try DaveLive.Snapshot(restored, request: lockPacket).locked, ["gold"])
            restored[25] ^= 1
            XCTAssertThrowsError(try DaveLive.Snapshot(restored, request: lockPacket))
            for generation: Any in [0, 2, -1, 1.25, true, "1", NSNull(), UInt64(UInt32.max) + 1] {
                for command in [SelectedWorkerCommand.setValue, .setLock] {
                    var params: [String: Any] = ["field": "gold", "generation": generation]
                    if command == .setLock { params["locked"] = true } else { params["value"] = 538 }
                    do {
                        _ = try DaveLive.packet(command, params, observed: snap)
                        XCTFail("accepted a stale or malformed scene edit")
                    } catch let error as WorkerFailure {
                        let stale = (generation as? Int).map { $0 == 0 || $0 == 2 } ?? false
                        XCTAssertTrue(error.code == (stale ? "not_ready" : "invalid_request"))
                    }
                }
            }
            XCTAssertTrue((try? DaveLive.packet(.setValue, ["field": "gold", "value": 538], observed: snap)) == nil)
            // A story lock defers only the new speed. The previous rate cannot serve
            // as confirmation of the plan, even if it had been active before the lock.
            let plan = DaveLive.settingsPacket(speed)
            var clock = plan.echo + observation.dropFirst(plan.echo.count)
            let pending = try DaveLive.Snapshot(clock, request: plan)
            XCTAssertTrue(pending.active == mask && pending.values["gameSpeed"] == nil && pending.values["gold"] == 4305)
            clock[7] |= DaveLive.features["gameSpeed"]!
            clock[8] = clock[7]
            clock[10] |= 1 << 10
            clock[gameSpeed] = Float(2).bitPattern
            XCTAssertTrue((try? DaveLive.Snapshot(clock, request: plan)) == nil)
            clock[gameSpeed] = plan.value.bitPattern
            let applied = try DaveLive.Snapshot(clock, request: plan)
            XCTAssertTrue(applied.values["gameSpeed"] == speed.speed)
            for (index, invalid) in [(0, UInt32(0xd8)), (4, 1), (19, 2049), (8, 0), (13, 2), (21, Float(2).bitPattern), (22, 0)] {
                var bad = observation
                bad[index] = invalid
                XCTAssertTrue((try? DaveLive.Snapshot(bad, request: read)) == nil)
            }
            var thawed = observation
            thawed[8] = DaveLive.features["perfectCatch"]!
            thawed[19] = 0
            let afterRelease = try DaveLive.Snapshot(thawed, request: read)
            XCTAssertTrue(afterRelease.frozenFish == 0 && afterRelease.removedStops == 6)
            thawed[8] = 0
            thawed[19] = 1
            XCTAssertTrue((try? DaveLive.Snapshot(thawed, request: read)) == nil)

            // A running rate must be the requested one. Without a scene only the shared
            // rules and the save's own actions can be reported.
            let both = try gain.setting(.setFeature, ["feature": "itemMultiplier", "enabled": true])!
            let rates = DaveLive.settingsPacket(both)
            XCTAssertTrue(rates.first == Float(2).bitPattern && rates.second == Float(2.5).bitPattern)
            let scaled = DaveLive.features["itemMultiplier"]!
            let storage = DaveLive.actions["storage"]!
            var loading: [UInt32] = rates.echo + [1, scaled | storage, scaled, 0, 0, 0, 3, 0, 0, 0, 0, 0, mask | scaled, 0, 0]
            loading += [Float(1).bitPattern, Float(2.5).bitPattern, 0, 0, 0, 0]
            loading += Array(repeating: 0, count: 30)
            let gains = try DaveLive.Snapshot(loading, request: rates)
            XCTAssertTrue(gains.rates == ["itemMultiplier": 2.5] && gains.values.isEmpty)
            for (index, invalid) in [(22, Float(2).bitPattern), (7, mask | scaled), (8, scaled | storage)] {
                var bad = loading
                bad[index] = invalid
                XCTAssertTrue((try? DaveLive.Snapshot(bad, request: rates)) == nil)
            }

            let shells: [String: Any] = ["store": "inventory", "item": 1015001, "count": 40, "generation": 1]
            let order = try DaveLive.packet(.setItemCount, shells, observed: snap)
            XCTAssertTrue(order.action == 0x0800_0001 && order.first == 1015001 && order.second == 40)
            let refusedItems: [(String, Any)] = [("store", "crew"), ("item", 0), ("item", 1.5), ("count", -1), ("count", 10000), ("count", true),
                                                ("generation", 0), ("generation", 2), ("generation", NSNull())]
            for (key, invalid) in refusedItems {
                var bad = shells
                bad[key] = invalid
                XCTAssertTrue((try? DaveLive.packet(.setItemCount, bad, observed: snap)) == nil)
            }
            let disable = try DaveLive.packet(.disableAll, [:], observed: snap)
            let disconnect = try DaveLive.packet(.disconnect, [:], observed: snap)
            XCTAssertTrue(disable.enabled && disable.carries(.disableAll) && !disable.carries(.disconnect))
            XCTAssertTrue(!disconnect.enabled && disconnect.carries(.disconnect) && !disconnect.carries(.disableAll))
            let jobCommands: [SelectedWorkerCommand] = [.waterCrops, .ripenCrops, .breedFish]
            let jobs = try jobCommands.map { try DaveLive.packet($0, ["generation": snap.generation], observed: snap).action }
            XCTAssertTrue(jobs == [0x1000_0001, 0x1000_0002, 0x1000_0003])
            for job in jobCommands {
                XCTAssertThrowsError(try DaveLive.packet(job, [:], observed: snap))
                XCTAssertThrowsError(try DaveLive.packet(job, ["generation": snap.generation + 1], observed: snap))
            }
            let tag = UInt32(DaveLive.Packet.tag)
            let owned = try DaveLive.ItemCounts([tag, 0x0400_0000, 0b10011, 2, 0, 1023001, 12, 1, 1015001, 99])
            XCTAssertTrue(owned.stores == ["ingredients": ["1023001": 12], "inventory": ["1015001": 99], "jungleItems": [:]])
            let brokenCounts: [[UInt32]] = [
                [tag, 0x0400_0000, 1, 2, 0, 1023001, 12], [tag, 0x0400_0000, 1, 1, 1, 1015001, 9],
                [tag, 0x0400_0000, 1, 1, 0, 1023001, 0], [tag, 0x0400_0000, 32, 0], [tag, 0, 1, 0],
                [tag, 0x0400_0000, 1, 2, 0, 1023001, 12, 0, 1023001, 3], [tag, 0x0400_0000, 1, 1, 0, 0, 3]
            ]
            for bad in brokenCounts { XCTAssertTrue((try? DaveLive.ItemCounts(bad)) == nil) }

        }
    }

    func testCSceneReceiptProjection() async throws {
        try await MainActor.run {

            // Verify the actual C policy receipts through the production Swift decoder.
            // These values come from the in-memory scene, including a stale refusal.
            let path = try XCTUnwrap(ProcessInfo.processInfo.environment["MGT_XCTEST_RECEIPTS"])
            let stream = try String(contentsOfFile: path, encoding: .utf8)
            let replies = try stream.split(separator: "\n").map { try JSONDecoder().decode([UInt32].self, from: Data($0.utf8)) }
            let isCount = { (words: [UInt32]) in words.dropFirst().first == DaveLive.Packet.counts.action }
            let receipts = try replies.filter { !isCount($0) }.map { words -> (request: DaveLive.Packet, frame: DaveLive.Snapshot) in
                let echo = Array(words.prefix(6))
                guard echo.count == 6 else { throw WorkerFailure.invalid("C fixture did not echo the request") }
                let request = DaveLive.Packet(action: echo[1], enabled: echo[2] == 1, value: Float(bitPattern: echo[3]),
                                              first: echo[4], second: echo[5])
                return (request, try DaveLive.Snapshot(words, request: request))
            }
            let frames = receipts.map(\.frame)
            let menu = try XCTUnwrap(DaveLive.features["keepMenuPortions"])
            XCTAssertTrue(frames.contains { $0.active == menu && $0.region == 2 })
            XCTAssertTrue(frames.contains { $0.requested == menu && $0.region == 1 && $0.available & menu == 0 })
            // A later worker proves a lost command with the checks of a live reply, and only
            // for a command that sends this kind of packet.
            let settings: Set<SelectedWorkerCommand> = [.setFeature, .setGameSpeed, .setMultiplier]
            var kinds = Set<Set<SelectedWorkerCommand>>()
            for (request, frame) in receipts {
                var words = try XCTUnwrap(replies.first { $0.starts(with: request.echo) && $0[12] == UInt32(frame.generation) })
                func prove(_ command: SelectedWorkerCommand) throws -> [String: Any]? {
                    DaveLive.Snapshot.provenRetainedReply(try JSONEncoder().encode(words), method: command.rawValue)?
                        .snapshot.receipt(method: command.rawValue, requestID: "lost", sequence: 4)
                }
                func carries(_ command: SelectedWorkerCommand) throws -> Bool {
                    DaveLive.Snapshot.carriesRetainedReceipt(try JSONEncoder().encode(words), method: command.rawValue)
                }
                let kind: Set<SelectedWorkerCommand>
                switch request.action {
                case 16: kind = request.enabled ? [.disableAll] : [.disconnect]
                case 0x1000_0001: kind = [.waterCrops]
                case 0x1000_0002: kind = [.ripenCrops]
                case 0x1000_0003: kind = [.breedFish]
                case let action where action >> 31 == 1: kind = [.setValue]
                case let action where action >> 30 == 1: kind = [.setLock]
                case let action where action >> 29 == 1: kind = settings
                case let action where action >> 27 == 1: kind = [.setItemCount]
                default: kind = []
                }
                kinds.insert(kind)
                for command in SelectedWorkerCommand.allCases {
                    let record = try prove(command)
                    XCTAssertTrue((record != nil) == kind.contains(command), "\(command) \(request)")
                    XCTAssertEqual(try carries(command), kind.contains(command), "\(command) \(request)")
                    guard let record else { continue }
                    XCTAssertTrue(record["accepted"] is Bool && record["generation"] as? Int == Int(frame.generation))
                    XCTAssertTrue(record["requestId"] as? String == "lost" && record["method"] as? String == command.rawValue)
                }
                words[words.count - 1] = Float.nan.bitPattern
                for command in kind {
                    XCTAssertNil(try prove(command))
                    XCTAssertTrue(try carries(command)) // Authentic terminal envelope, but unconfirmed effect.
                }
                words[0] ^= 1
                for command in kind { XCTAssertFalse(try carries(command)) } // Foreign packet tag is not an envelope.
                words[0] ^= 1
                words.removeLast()
                for command in kind { XCTAssertFalse(try carries(command)) } // Truncated shape is not an envelope.
            }
            // Native transport now retains terminal bytes regardless of
            // business meaning. The production typed proof still rejects
            // malformed arrays, booleans and diagnostic text.
            for bytes in ["", "[]", "{}", "[1,-2]", "[1,a]", "[1", "MGT_OUTCOME_UNKNOWN: lost"] {
                XCTAssertNil(DaveLive.Snapshot.provenRetainedReply(Data(bytes.utf8),
                    method: SelectedWorkerCommand.waterCrops.rawValue))
            }
            XCTAssertTrue(kinds.isSuperset(of: [settings, [.setValue], [.setLock], [.setItemCount], [.waterCrops], [.ripenCrops], [.breedFish],
                                                [.disableAll], [.disconnect]]))
            XCTAssertTrue(Set(frames.map(\.region)) == [0, 1, 2, 3])
            let counted = try replies.filter(isCount).map { try DaveLive.ItemCounts($0).stores }
            XCTAssertTrue(counted == [["ingredients": ["1023001": 12], "inventory": ["1015001": 99], "jungleItems": [:]]])
            // The stack limit, the refusals and the finished harvest arrive as reported.
            let stock = receipts.filter { $0.request.action == 0x0800_0001 }.map(\.frame)
            XCTAssertTrue(stock.prefix(4).map(\.accepted) == [true, true, false, false])
            XCTAssertTrue(stock.prefix(3).map(\.results) == [[4, 40], [40, 99], [99, 99]])
            // Each replacement save refuses one edit without touching its items.
            XCTAssertTrue(stock.dropFirst(4).map(\.accepted) == [false, true, true, false, true, false, true, false, true])
            XCTAssertTrue(stock.dropFirst(4).map(\.results) == [[0, 0], [99, 21], [21, 22], [0, 0], [22, 24],
                                                                   [0, 0], [24, 26], [0, 0], [26, 28]])
            let farm = receipts.filter { $0.request.action >> 28 == 1 }.map(\.frame)
            XCTAssertEqual(farm.map(\.accepted), [true, false, false, true, false, true, false, true])
            XCTAssertEqual(farm.map { $0.results[0] }, [6, 0, 0, 6, 0, 6, 0, 6])
            let noConsume = try XCTUnwrap(DaveLive.features["noMaterialConsume"])
            let sharedRules = ["moneyMultiplier", "itemMultiplier", "fishFarmIgnoreDensity"].reduce(UInt32.zero) { $0 | DaveLive.features[$1]! }
            let running = frames.filter { $0.rates == ["moneyMultiplier": 2, "itemMultiplier": 3.5] }
            XCTAssertTrue(running.map(\.region) == [0, 1, 3])
            // This scene cannot offer Keep Materials. It was requested but never shows as running.
            XCTAssertTrue(running.allSatisfy { $0.active & sharedRules == sharedRules && ($0.active | $0.available) & noConsume == 0 })
            XCTAssertTrue(frames.contains { $0.rates == ["moneyMultiplier": 100] })
            let staleEdits = receipts.filter { !$0.frame.accepted && $0.request.action >= 0x4000_0000 }
            XCTAssertTrue(staleEdits.map { $0.frame.values["gold"] } == [3])
            XCTAssertTrue(frames.filter { $0.region == 0 }.allSatisfy { $0.active & ~sharedRules == 0 && $0.values.isEmpty && $0.locked.isEmpty })
            let refilled = try XCTUnwrap(frames.first { $0.values["drones"] == 3 })
            let drones = try XCTUnwrap(DaveLive.features["infiniteDrones"])
            XCTAssertTrue(refilled.active & drones != 0)
            let service = try XCTUnwrap(frames.first { $0.region == 2 })
            let customers = try XCTUnwrap(DaveLive.features["patientCustomers"])
            XCTAssertTrue(service.active & customers != 0)
            let wasabi = try XCTUnwrap(DaveLive.features["infiniteWasabi"])
            XCTAssertTrue(frames.contains { $0.values["wasabi"] == 0 && $0.available & wasabi != 0 && $0.active & wasabi == 0 })
            XCTAssertTrue(frames.contains { $0.values["wasabi"] == 0 && $0.active & wasabi != 0 })
            XCTAssertTrue(frames.contains { $0.values["drones"] == 0 && $0.active & drones != 0 })
            let traps = try XCTUnwrap(DaveLive.features["infiniteTraps"])
            XCTAssertTrue(frames.contains { $0.values["traps"] == 0 && $0.active & traps != 0 })
            let ammo = try XCTUnwrap(DaveLive.features["ammo"])
            XCTAssertTrue(frames.contains { $0.values["rounds"] == 0 && $0.active & ammo != 0 })
            XCTAssertTrue(frames.contains { $0.requested == ammo && $0.available & ammo == 0 && $0.active & ammo == 0 })
            XCTAssertTrue(frames.contains { $0.values["drones"] == 4 && $0.values["traps"] == 3 && $0.available & (drones | traps) == 0 })
            let stamina = try XCTUnwrap(DaveLive.features["infiniteStamina"])
            XCTAssertTrue(frames.contains { $0.values["stamina"] == 0 && $0.active & stamina != 0 })
            XCTAssertTrue(service.values["stamina"] == 0.5 && service.values["oxygenLevel"] == nil)
            XCTAssertTrue(service.generation != refilled.generation && service.locked.isEmpty)
            let loading = try XCTUnwrap(frames.first { $0.region == 0 })
            XCTAssertTrue((try? DaveLive.packet(.setLock, ["field": "gold", "locked": true,
                "generation": loading.generation], observed: loading)) == nil)
            print("dave_scene_receipts_ok", frames.count)
        }
    }
}
