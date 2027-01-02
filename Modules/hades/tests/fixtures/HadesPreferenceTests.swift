import Foundation
import XCTest

final class HadesPreferenceTests: XCTestCase {
    func testPackReadingsFollowTheirOwnerNotDetachedPlaceholders() throws {
        var prefs = HadesPreferences.defaults
        prefs["invincibility"] = true
        prefs["moneyLock"] = 17
        var receipt = HadesPreferences.detached(prefs)
        var controls = HadesPackReadings.controls(receipt)
        XCTAssertEqual(controls["invincibility"]?["value"] as? Bool, true)
        XCTAssertEqual(controls["invincibility"]?["active"] as? Bool, false)
        XCTAssertEqual(controls["gameSpeed"]?["readback"] as? [String: String], ["kind": "setting"])
        XCTAssertNil(controls["money"]?["value"])
        XCTAssertNil(controls["health"]?["maximum"])
        XCTAssertEqual(controls["moneyLock"]?["value"] as? Bool, true)
        XCTAssertEqual(controls["moneyLock"]?["active"] as? Bool, false)

        receipt["connected"] = true
        receipt["heroReady"] = true
        receipt["target"] = ["heroId": "first"]
        receipt["activeFeatures"] = ["invincibility": true]
        receipt["money"] = 17
        receipt["health"] = 3
        receipt["maxHealth"] = 22
        controls = HadesPackReadings.controls(receipt)
        XCTAssertEqual(controls["invincibility"]?["active"] as? Bool, true)
        // Even a ready Hero displaying numeric fields is not the exact
        // raw-edit owner until native save/run/room/map scope is present.
        XCTAssertNil(controls["money"]?["binding"])
        XCTAssertEqual(controls["money"]?["value"] as? Int, 17)
        XCTAssertNotNil(controls["money"]?["issue"])
        XCTAssertNil(controls["moneyLock"]?["binding"])
        XCTAssertEqual(controls["moneyLock"]?["active"] as? Bool, false)
        receipt["metricOwner"] = ""
        controls = HadesPackReadings.controls(receipt)
        XCTAssertNil(controls["money"]?["binding"])
        XCTAssertNotNil(controls["money"]?["issue"])
        receipt["metricOwner"] = "exact-scope"
        controls = HadesPackReadings.controls(receipt)
        XCTAssertEqual(controls["health"]?["maximum"] as? Int, 22)
        XCTAssertEqual(controls["maxHealth"]?["value"] as? Int, 22)
        XCTAssertEqual(controls["money"]?["value"] as? Int, 17)
        XCTAssertEqual(controls["moneyLock"]?["active"] as? Bool, true)
        XCTAssertEqual(controls["money"]?["binding"] as? [String: [String: String]], ["target": ["heroId": "first", "metricOwner": "exact-scope"]])
        receipt.removeValue(forKey: "target")
        controls = HadesPackReadings.controls(receipt)
        XCTAssertNil(controls["money"]?["value"])
        XCTAssertNil(controls["money"]?["binding"])
        XCTAssertEqual(controls["moneyLock"]?["active"] as? Bool, false)
    }

    func testDisableAllFeedbackRequiresExactEffectsAndClockRelease() {
        var receipt = HadesPreferences.detached(HadesPreferences.defaults)
        receipt["connected"] = true
        receipt["invincible"] = false
        receipt["activeFeatures"] = Dictionary(uniqueKeysWithValues: HadesPreferences.featureKeys.map { ($0, false) })
        var features = receipt["features"] as! HadesPreferences.Fields
        features["gameSpeed"] = ["desired": 1, "actual": 1]
        receipt["features"] = features
        XCTAssertEqual(HadesPackReadings.shortcutFeedback("disable_all", params: [:], receipt: receipt), "disabled")
        receipt["moneyLocked"] = true
        receipt["moneyLock"] = 75
        XCTAssertEqual(HadesPackReadings.shortcutFeedback("disable_all", params: [:], receipt: receipt), "unconfirmed")
        receipt["moneyLocked"] = false
        receipt["moneyLock"] = NSNull()
        features["gameSpeed"] = ["desired": 1, "actual": 2]
        receipt["features"] = features
        XCTAssertEqual(HadesPackReadings.shortcutFeedback("disable_all", params: [:], receipt: receipt), "unconfirmed")
    }

    func testMetricGrantOnlyCoversProvenOwnerAndActualCoefficient() throws {
        let token = UUID()
        var receipt = HadesPreferences.detached(HadesPreferences.defaults)
        var report: [String: Any] = ["controls": HadesPackReadings.controls(receipt)]
        HadesPackReadings.addMetricGrant(.init(token: token, phase: .awaitingOwner), to: &report)
        var controls = try XCTUnwrap(report["controls"] as? [String: [String: Any]])
        for id in ["health", "maxHealth", "healthLock"] {
            XCTAssertEqual(controls[id]?["preEntry"] as? [String: String],
                           ["token": token.uuidString, "phase": "awaitingOwner"])
            XCTAssertNil(controls[id]?["value"])
            XCTAssertNil(controls[id]?["binding"])
        }
        XCTAssertNotNil(controls["money"]?["issue"])
        XCTAssertNotNil(controls["godGauge"]?["issue"])
        XCTAssertNil(controls["damageMultiplier"]?["preEntry"])
        receipt["connected"] = true
        receipt["heroReady"] = true
        receipt["target"] = ["heroId": "first"]
        receipt["metricOwner"] = "same-save/run/Hero/map"
        receipt.removeValue(forKey: "health")
        receipt["maxHealth"] = 50
        receipt["metricGaugeReady"] = false
        receipt["godGauge"] = 22
        receipt["metricApplied"] = ["damageMultiplier": 1]
        var configured = receipt["features"] as! HadesPreferences.Fields
        configured["damageMultiplier"] = 3
        receipt["features"] = configured
        report["controls"] = HadesPackReadings.controls(receipt)
        HadesPackReadings.addMetricGrant(.init(token: token, phase: .eligibleOwner), to: &report)
        controls = try XCTUnwrap(report["controls"] as? [String: [String: Any]])
        let binding = ["target": ["heroId": "first", "metricOwner": "same-save/run/Hero/map"]]
        XCTAssertNil(controls["health"]?["value"])
        XCTAssertNil(controls["health"]?["issue"])
        XCTAssertEqual(controls["health"]?["binding"] as? [String: [String: String]], binding)
        XCTAssertEqual(controls["healthLock"]?["binding"] as? [String: [String: String]], binding)
        XCTAssertEqual(controls["health"]?["ceiling"] as? Int, 50)
        XCTAssertEqual(controls["health"]?["preEntry"] as? [String: String],
                       ["token": token.uuidString, "phase": "eligibleOwner"])
        XCTAssertNil(controls["godGauge"]?["preEntry"])
        XCTAssertNotNil(controls["godGauge"]?["issue"])
        XCTAssertEqual(controls["godGauge"]?["value"] as? Int, 22)
        receipt["health"] = 30
        receipt["healthLocked"] = true
        receipt["healthLock"] = ["current": 29, "max": 50]
        XCTAssertFalse(HadesPreferences.matchesRawLock("healthLock", locked: true, receipt: receipt))
        XCTAssertEqual(HadesPackReadings.controls(receipt)["healthLock"]?["active"] as? Bool, false)
        receipt["healthLock"] = ["current": 30, "max": 50]
        XCTAssertTrue(HadesPreferences.matchesRawLock("healthLock", locked: true, receipt: receipt))
        XCTAssertEqual(HadesPackReadings.controls(receipt)["healthLock"]?["active"] as? Bool, true)
        XCTAssertEqual(controls["damageMultiplier"]?["value"] as? Int, 3)
        XCTAssertEqual((controls["damageMultiplier"]?["readback"] as? [String: Any])?["value"] as? Double, 1)
    }

    func testPackAcquisitionAndCurrentEffectsUseActualCatalogAndPhysicalInstance() throws {
        let module = URL(fileURLWithPath: try XCTUnwrap(ProcessInfo.processInfo.environment["MGT_HADES_PACK_FIXTURE_ROOT"]))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try! FileManager.default.removeItem(at: root) }
        try FileManager.default.copyItem(at: module.appendingPathComponent("data"), to: root.appendingPathComponent("data"))
        for language in ["en", "zh-CN"] {
            let file = "hades.\(language).json"
            try FileManager.default.copyItem(at: module.appendingPathComponent("presentation/Localization/" + file),
                                             to: root.appendingPathComponent(file))
        }
        let catalog = try HadesCatalog(directory: root.appendingPathComponent("data"))
        let packTraits = try catalog.packTraits(in: root)
        let cached = try HadesPackReadings.CatalogWireValues(packTraits)
        func checkReceipt(_ report: [String: Any]?) throws {
            var body: [String: Any] = ["operation": "test", "error": NSNull(), "sample": -0.0]
            body["workbench"] = report
            let reply = WorkerReply(body, scope: .process(42))
            let identity = WorkerConfiguration.identity
            let expected = try reply.wireResponse.encode(id: "observe", identity: identity)
            let actual = try cached.response(reply).encode(id: "observe", identity: identity)
            XCTAssertTrue(try BackendValue(TrainerJSON.object(with: expected)).sameWireIdentity(
                as: BackendValue(TrainerJSON.object(with: actual))))
        }
        try checkReceipt(nil)
        var report: [String: Any] = ["controls": [String: [String: Any]]()]
        var receipt = HadesPreferences.detached(HadesPreferences.defaults)
        packTraits.add(to: &report, receipt: receipt)
        try checkReceipt(report)
        XCTAssertNoThrow(try JSONSerialization.data(withJSONObject: report))
        let lists = try XCTUnwrap(report["lists"] as? [String: [[String: Any]]])
        let initial = try XCTUnwrap(report["controls"] as? [String: [String: Any]])
        let sources = try XCTUnwrap(lists["exactSources"])
        XCTAssertGreaterThan(sources.count, 5)
        let exact = try XCTUnwrap(initial["exactTrait"]?["variants"] as? [String: [String: Any]])
        let found = exact.values.flatMap { lists[$0["list"] as! String]! }
        let equipment = try XCTUnwrap(found.first { $0["id"] as? String == "AchillesPatroclusAssistTrait" })
        XCTAssertTrue((equipment["help"] as? [String: String])?["en"]?.contains("… marks values") == true)
        let variants = found.filter { ($0["id"] as! String).hasPrefix("BouldyBlessing_") }
        XCTAssertEqual(Set(variants.flatMap { $0["detail"] as? [[String: Any]] ?? [] }.compactMap { $0["key"] as? String }),
                       Set(["armor", "attack", "money", "ambiguity", "cast", "special", "speed"].map { "hades.bouldyVariant." + $0 }))
        XCTAssertEqual(lists["chaosCurses"]?.count, 13)
        let curse = try XCTUnwrap(lists["chaosCurses"]?.first)
        XCTAssertNotEqual(curse["enabled"] as? Bool, false)
        XCTAssertNotNil(initial["acquireExact"]?["issue"])
        XCTAssertEqual(initial["acquireExact"]?["allowedSubjects"] as? [String], [])
        XCTAssertEqual(initial["acquireChaos"]?["allowedSubjects"] as? [String], [])
        let levels = try XCTUnwrap(initial["exactLevel"]?["variants"] as? [String: [String: Any]])
        XCTAssertEqual(levels["AchillesPatroclusAssistTrait"]?["value"] as? Int, 1)
        XCTAssertEqual(levels["AchillesPatroclusAssistTrait"]?["inputEnabled"] as? Bool, false)

        // Each weapon heads its own Aspects, which are applied and never acquired.
        XCTAssertEqual((sources.last?["title"] as? [String: Any])?["key"] as? String, "hades.aspect")
        let aspects = try XCTUnwrap(lists[exact[sources.last!["id"] as! String]!["list"] as! String])
        let weapons = Dictionary(grouping: aspects) { ($0["sectionNames"] as! [String: String])["en"]! }
        XCTAssertEqual(weapons.mapValues(\.count), ["Stygian Blade": 4, "Eternal Spear": 4, "Shield of Chaos": 4,
                                                    "Heart-Seeking Bow": 4, "Twin Fists": 4, "Adamant Rail": 4])
        XCTAssertEqual(aspects.first { $0["id"] as? String == "SwordConsecrationTrait" }?["names"] as? [String: String],
                       ["en": "Aspect of Arthur", "zh-CN": "亚瑟形态"])
        XCTAssertEqual(levels["SwordConsecrationTrait"]?["inputEnabled"] as? Bool, false)
        func aspectState(_ report: [String: Any], _ id: String) throws -> (warned: [String], exact: [String: Any], apply: [String: Any]) {
            let rows = try XCTUnwrap((report["lists"] as? [String: [[String: Any]]])?["exact:aspect"])
            let controls = try XCTUnwrap(report["controls"] as? [String: [String: Any]])
            func action(_ name: String) -> [String: Any] {
                (controls[name]?["subjectActions"] as? [String: [String: Any]])?[id] ?? [:]
            }
            return (rows.filter { ($0["warnings"] as? [[String: Any]])?.first?["key"] as? String == "hades.warning.aspectUnsuited" }
                .map { $0["id"] as! String }.sorted(), action("acquireExact"), action("applyAspect"))
        }
        let detachedAspect = try aspectState(report, "SwordConsecrationTrait")
        XCTAssertEqual(detachedAspect.warned, [])
        XCTAssertEqual(detachedAspect.exact["hidden"] as? Bool, true)
        XCTAssertEqual((detachedAspect.apply["button"] as? [String: Any])?["key"] as? String, "hades.forceEquip")
        XCTAssertNil(detachedAspect.apply["hidden"])
        let detachedBoon = try aspectState(report, "AphroditeWeaponTrait")
        XCTAssertNil(detachedBoon.exact["hidden"])
        XCTAssertEqual(detachedBoon.apply["hidden"] as? Bool, true)
        XCTAssertEqual(initial["applyAspect"]?["allowedSubjects"] as? [String], [])

        receipt["connected"] = true
        receipt["heroReady"] = true
        receipt["pid"] = 42
        receipt["target"] = ["heroId": "hero-A"]
        for scene in ["house", "courtyard"] {
            receipt["scene"] = scene
            packTraits.add(to: &report, receipt: receipt, observedPID: 42)
            let hub = try XCTUnwrap((report["controls"] as? [String: [String: Any]])?["applyAspect"])
            XCTAssertEqual((hub["issue"] as? [String: Any])?["key"] as? String, "hades.error.forceEquipmentUnavailable", scene)
            XCTAssertEqual(hub["allowedSubjects"] as? [String], [], scene)
        }
        receipt["scene"] = "run"
        // The mark follows what the Hero holds, and no mark takes a choice away.
        func held(_ name: String) -> [String: Any] {
            ["instanceId": name, "name": name, "rarity": "Common", "level": 1, "canRemove": true, "limitation": ""]
        }
        for (name, expected) in [("SwordHeavySecondStrikeTrait", ["SwordConsecrationTrait"]),
                                 ("FistSpecialFireballTrait", ["FistDetonateTrait", "FistVacuumTrait"]),
                                 ("ZeusRangedTrait", ["ShieldLoadAmmoTrait"]),
                                 ("ShieldLoadAmmo_ZeusRangedTrait",
                                  ["ShieldBaseUpgradeTrait", "ShieldRushBonusProjectileTrait", "ShieldTwoShieldTrait"]),
                                 ("ZeusWeaponTrait", [])] {
            receipt["traits"] = [held("SwordBaseUpgradeTrait"), held(name)]
            packTraits.add(to: &report, receipt: receipt, observedPID: 42)
            try checkReceipt(report)
            XCTAssertEqual(try aspectState(report, name).warned, expected, name)
            let controls = try XCTUnwrap(report["controls"] as? [String: [String: Any]])
            XCTAssertNil(controls["applyAspect"]?["issue"], name)
            XCTAssertEqual((controls["applyAspect"]?["allowedSubjects"] as? [String])?.count, 24, name)
            XCTAssertEqual(controls["applyAspect"]?["binding"] as? [String: [String: String]], ["target": ["heroId": "hero-A"]])
            XCTAssertFalse((controls["acquireExact"]?["allowedSubjects"] as? [String] ?? []).contains("SwordConsecrationTrait"))
        }
        let a: [String: Any] = ["instanceId": "one", "name": "AmmoReclaimTrait", "rarity": "Common",
            "level": 2, "canEdit": true, "canRemove": true, "remainingUses": 4, "canSetUses": true, "limitation": ""]
        let b: [String: Any] = ["instanceId": "two", "name": "AmmoReclaimTrait", "rarity": "Rare",
            "level": 3, "canEdit": false, "canRemove": false, "limitation": "duplicateName"]
        receipt["traits"] = [a, b]
        packTraits.add(to: &report, receipt: receipt, observedPID: 42)
        try checkReceipt(report)
        let invalid = cached.response(WorkerReply(["workbench": report, "invalid": Date()]))
        XCTAssertThrowsError(try invalid.encode(id: "observe", identity: WorkerConfiguration.identity))
        let live = try XCTUnwrap(report["controls"] as? [String: [String: Any]])
        XCTAssertFalse((live["acquireExact"]?["allowedSubjects"] as? [String] ?? []).isEmpty)
        XCTAssertFalse((live["acquireChaos"]?["allowedSubjects"] as? [String] ?? []).isEmpty)
        let choices = try XCTUnwrap(live["currentTrait"]?["choices"] as? [[String: Any]])
        XCTAssertEqual(choices.map { $0["id"] as! String }, ["one", "two"])
        XCTAssertEqual(live["setTraitLevel"]?["allowedSubjects"] as? [String], ["one"])
        XCTAssertEqual(live["setTraitUses"]?["allowedSubjects"] as? [String], ["one"])
        for id in ["currentLevel", "currentRarity"] {
            let rows = try XCTUnwrap(live[id]?["variants"] as? [String: [String: Any]])
            XCTAssertNil(rows["one"]?["issue"])
            XCTAssertEqual((rows["two"]?["issue"] as? [String: Any])?["key"] as? String, "hades.limitation.duplicateName")
        }
        // A button that this effect disables says why. A usable one has nothing to explain.
        for id in ["setTraitLevel", "setTraitRarity", "removeTrait"] {
            let actions = try XCTUnwrap(live[id]?["subjectActions"] as? [String: [String: Any]])
            XCTAssertNil(actions["one"]?["issue"], id)
            XCTAssertEqual((actions["two"]?["issue"] as? [String: Any])?["key"] as? String, "hades.limitation.duplicateName", id)
        }
        let current = try XCTUnwrap(live["currentUses"]?["variants"] as? [String: [String: Any]])
        XCTAssertEqual(current["one"]?["value"] as? Int, 4)
        XCTAssertEqual(current["two"]?["omitted"] as? Bool, true)
        XCTAssertEqual(live["currentTrait"]?["selectionOwner"] as? NSDictionary, ["pid": 42, "heroId": "hero-A"] as NSDictionary)
        // A confirmed replacement is a single receipt, not a persisted
        // Worker preference. The normal projection still defaults to first.
        var replacement = a
        replacement["instanceId"] = "new"
        receipt["traits"] = [b, replacement]
        packTraits.add(to: &report, receipt: receipt, observedPID: 42, replacement: .init(previous: "one", successor: "new"))
        let preferred = try XCTUnwrap(report["controls"] as? [String: [String: Any]])
        XCTAssertEqual(preferred["currentTrait"]?["selected"] as? String, "two")
        XCTAssertEqual(preferred["currentTrait"]?["selectionReplacement"] as? [String: String], ["previous": "one", "successor": "new"])
        packTraits.add(to: &report, receipt: receipt, observedPID: 42)
        let ordinary = try XCTUnwrap(report["controls"] as? [String: [String: Any]])
        XCTAssertEqual(ordinary["currentTrait"]?["selected"] as? String, "two")
        XCTAssertNil(ordinary["currentTrait"]?["selectionReplacement"])
        // The catalogue must not infer a native owner from a raw PID, even
        // when it has a valid replacement row; only the caller supplies it.
        for pid in [Int32?.none, .some(0)] {
            packTraits.add(to: &report, receipt: receipt, observedPID: pid,
                           replacement: .init(previous: "one", successor: "new"))
            let unowned = try XCTUnwrap(report["controls"] as? [String: [String: Any]])
            XCTAssertNil(unowned["currentTrait"]?["selectionOwner"])
            XCTAssertNil(unowned["currentTrait"]?["selectionReplacement"])
            XCTAssertEqual(unowned["currentTrait"]?["selected"] as? String, "two")
        }
        receipt["traits"] = [a, a]
        packTraits.add(to: &report, receipt: receipt, observedPID: 42)
        let malformed = try XCTUnwrap(report["controls"] as? [String: [String: Any]])
        XCTAssertEqual((malformed["currentTrait"]?["choices"] as? [[String: Any]])?.count, 0)
        XCTAssertEqual(malformed["setTraitLevel"]?["allowedSubjects"] as? [String], [])
        receipt["traits"] = [a, b]
        let levelChange = try HadesPackReadings.traitComponentRequest(
            ["instanceId": "one", "level": 5, "rarity": "Legendary"], traits: [a, b], levelEdit: true)
        XCTAssertEqual(levelChange["rarity"] as? String, "Common")
        XCTAssertEqual(levelChange["level"] as? Int, 5)
        let rarityChange = try HadesPackReadings.traitComponentRequest(
            ["instanceId": "two", "rarity": "Epic", "level": 99], traits: [a, b], levelEdit: false)
        XCTAssertEqual(rarityChange["level"] as? Int, 3)
        XCTAssertEqual(rarityChange["rarity"] as? String, "Epic")
        XCTAssertThrowsError(try HadesPackReadings.traitComponentRequest(["instanceId": "retired", "level": 5], traits: [a, b], levelEdit: true))

        receipt["heroReady"] = false
        packTraits.add(to: &report, receipt: receipt, observedPID: 42)
        try checkReceipt(report)
        let retired = try XCTUnwrap(report["controls"] as? [String: [String: Any]])
        XCTAssertEqual((retired["currentTrait"]?["choices"] as? [[String: Any]])?.count, 0)
        XCTAssertNil(retired["setTraitLevel"]?["binding"])
        XCTAssertEqual(retired["setTraitLevel"]?["allowedSubjects"] as? [String], [])
    }

    func testPackNativeProbabilityAndWaitingAreDistinctReadbacks() throws {
        var prefs = HadesPreferences.defaults
        prefs["fishingChance"] = 0
        var receipt = HadesPreferences.detached(prefs)
        let controls = HadesPackReadings.controls(receipt)
        XCTAssertEqual(controls["fishingChance"]?["value"] as? Int, 0)
        XCTAssertTrue(controls["chaosGateChance"]?["value"] is NSNull)
        XCTAssertNil(controls["fishingChance"]?["issue"])
        XCTAssertNotNil(controls["generateFishing"]?["issue"])
        receipt["status"] = "waiting"
        let waiting = try XCTUnwrap(HadesPackReadings.report(receipt, rewards: [:]))
        XCTAssertEqual(waiting["waiting"] as? Bool, true)
        receipt["connected"] = true
        let connectedWaiting = try XCTUnwrap(HadesPackReadings.report(receipt, rewards: [:]))
        XCTAssertEqual(connectedWaiting["waiting"] as? Bool, false)
        XCTAssertEqual((connectedWaiting["status"] as? [String: Any])?["key"] as? String, "host.status.awaitingScene")
        receipt["connected"] = false
        receipt["status"] = "incompatible"
        // Connect always refuses another build of this game, so the page must not suggest that it may work.
        let incompatible = try XCTUnwrap(HadesPackReadings.report(receipt, rewards: [:]))
        XCTAssertEqual((incompatible["status"] as? [String: Any])?["key"] as? String, "hades.error.unsupportedBuild")
        receipt["status"] = "not_running"
        let stopped = try XCTUnwrap(HadesPackReadings.report(receipt, rewards: [:]))
        XCTAssertEqual(stopped["waiting"] as? Bool, false)
        XCTAssertEqual((stopped["detail"] as? [String: Any])?["key"] as? String, "host.status.awaitingDetect")
        receipt["version"] = "38284"
        receipt["pid"] = 123
        receipt["runtimeRevision"] = "rev:12"
        let detected = try XCTUnwrap(HadesPackReadings.report(receipt, rewards: [:]))
        XCTAssertEqual((detected["detail"] as? [String: Any])?["key"] as? String, "host.status.buildDetailWithPID")
        XCTAssertEqual((detected["detail"] as? [String: Any])?["arguments"] as? [String], ["38284", "123"])
        XCTAssertEqual(detected["gameVersion"] as? String, "38284")
        XCTAssertEqual(detected["runtimeRevision"] as? String, "rev:12")
        receipt["releaseMetadataWarnings"] = ["steam-build"]
        var features = receipt["features"] as! [String: Any]
        var speed = features["gameSpeed"] as! [String: Any]
        speed["errorPresentation"] = "host.timeWarp.error.verifyFailed"
        speed["errorArguments"] = ["1.5", "-"]
        features["gameSpeed"] = speed
        receipt["features"] = features
        receipt["recovery"] = ["outcome": "confirmed", "pid": 123]
        let current = try XCTUnwrap(HadesPackReadings.report(receipt, rewards: [:]))
        let issues = current["currentIssues"] as! [[String: Any]]
        XCTAssertEqual(issues.compactMap { $0["id"] as? String }, ["release-metadata", "runtime.gameSpeed", "recovery"])
        XCTAssertEqual((issues[0]["text"] as? [String: Any])?["arguments"] as? [String], ["steam-build"])
        XCTAssertEqual((issues[1]["title"] as? [String: Any])?["key"] as? String, "host.control.gameSpeed")
        XCTAssertEqual((issues[2]["text"] as? [String: Any])?["key"] as? String, "hades.error.commandResultConnectionLost")
        receipt["recovery"] = ["outcome": "confirmed", "pid": 456]
        let retired = try XCTUnwrap(HadesPackReadings.report(receipt, rewards: [:]))
        XCTAssertEqual((retired["currentIssues"] as! [[String: Any]]).count, 2)
        receipt.removeValue(forKey: "releaseMetadataWarnings")
        receipt["features"] = HadesPreferences.detached(prefs)["features"]
        receipt["recovery"] = NSNull()
        XCTAssertNil(HadesPackReadings.report(receipt, rewards: [:])?["currentIssues"])
    }

    func testPackRoomAndBoonControlsReturnExistingActionArguments() throws {
        var receipt = HadesPreferences.detached(HadesPreferences.defaults)
        receipt["connected"] = true
        receipt["heroReady"] = true
        receipt["status"] = "ready"
        receipt["scene"] = "run"
        receipt["target"] = ["heroId": "one"]
        receipt["world"] = ["roomId": "room-A", "canFish": true, "canChaos": false, "chaosReason": "occupied", "objects": ["well"],
            "objectReasons": ["trove": "hades.chamberObject.empty"]] as [String: Any]
        let rewards: [String: [[String: Any]]] = ["olympian": [
            ["id": "ZeusUpgrade", "names": ["en": "Zeus", "zh-CN": "宙斯"]],
        ]]
        let gains: [[String: Any]] = [["id": "Money", "title": ["key": "hades.money"]], ["id": "MetaPoints"]]
        let objects: [[String: Any]] = [["id": "trove"], ["id": "well"], ["id": "purge"]]
        let report = try XCTUnwrap(HadesPackReadings.report(receipt, rewards: rewards, gainChoices: gains, chamberObjects: objects))
        XCTAssertNoThrow(try JSONSerialization.data(withJSONObject: report))
        let controls = try XCTUnwrap(report["controls"] as? [String: [String: Any]])
        XCTAssertEqual(controls["chamberObjectChoice"]?["selected"] as? String, "well")
        let offered = controls["chamberObjectChoice"]?["choices"] as? [[String: Any]]
        XCTAssertEqual(offered?.compactMap { $0["id"] as? String }, ["trove", "well"])
        XCTAssertEqual(offered?.first?["enabled"] as? Bool, false)
        XCTAssertEqual((controls["generateChamberObject"]?["binding"] as? [String: Any])?["roomId"] as? String, "room-A")
        XCTAssertEqual(controls["gainAmount"]?["value"] as? Int, 100)
        XCTAssertEqual(controls["gainResourceChoice"]?["selected"] as? String, "MetaPoints")
        XCTAssertEqual(controls["gainResource"]?["binding"] as? [String: [String: String]], ["target": ["heroId": "one"]])
        XCTAssertEqual((controls["generateFishing"]?["binding"] as? [String: Any])?["roomId"] as? String, "room-A")
        XCTAssertEqual((controls["generateChaosGate"]?["issue"] as? [String: String])?["key"], "hades.chaosGate.unavailable.occupied")
        // The last receipt still says that a game screen was open. Only the next attempt can tell whether it is.
        XCTAssertEqual(receipt["canOpenSellTraits"] as? Bool, false)
        XCTAssertEqual(controls["openSellTraits"]?["binding"] as? [String: [String: String]], ["target": ["heroId": "one"]])
        func poolIssue(_ changes: [String: Any?]) -> String? {
            var other = receipt
            for (key, value) in changes { other[key] = value }
            let control = HadesPackReadings.controls(other)["openSellTraits"]
            XCTAssertNil(control?["binding"])
            return (control?["issue"] as? [String: Any])?["key"] as? String
        }
        XCTAssertEqual(poolIssue(["scene": "house", "world": nil]), "hades.purgingPool.requiresChamber")
        XCTAssertEqual(poolIssue(["scene": "courtyard", "world": nil]), "hades.purgingPool.requiresChamber")
        XCTAssertEqual(poolIssue(["world": nil]), "hades.purgingPool.unavailable")
        XCTAssertEqual(poolIssue(["scene": "loading"]), "hades.purgingPool.unavailable")
        XCTAssertEqual(poolIssue(["heroReady": false]), "hades.error.heroNotReady")
        XCTAssertEqual(controls["rewardOlympian"]?["selected"] as? String, "ZeusUpgrade")
        XCTAssertEqual((controls["spawnOlympian"]?["binding"] as? [String: Any])?["roomId"] as? String, "room-A")
        XCTAssertNotNil(controls["spawnPickup"]?["issue"])
        // Another rarity setting in the request would undo a click that is still queued.
        XCTAssertNil(controls["forceLegendary"]?["binding"])
        XCTAssertNotNil(controls["forceLegendary"]?["issue"])
        XCTAssertNotNil(controls["forceDuo"]?["issue"])
        XCTAssertNil(controls["boonRarityTarget"]?["issue"])
        var enabledFeatures = receipt["features"] as! [String: Any]
        enabledFeatures["boonRarityEnabled"] = true
        receipt["features"] = enabledFeatures
        XCTAssertNil(HadesPackReadings.controls(receipt)["forceLegendary"]?["issue"])
        receipt["scene"] = "loading"
        receipt["heroReady"] = false
        let loading = HadesPackReadings.controls(receipt, rewards: rewards)
        XCTAssertNil(loading["gainResource"]?["binding"])
        XCTAssertNotNil(loading["gainResource"]?["issue"])
        XCTAssertNil(loading["spawnOlympian"]?["binding"])
        XCTAssertNil(loading["generateFishing"]?["binding"])
        XCTAssertNotNil(loading["rewardOlympian"]?["choices"])
        XCTAssertNil(HadesPackReadings.report(["profiles": []], rewards: rewards))

        // Core compares these scenes when the log missed the end of a load.
        func scene(_ changes: [String: Any?]) throws -> WorkbenchState.Scene? {
            var receipt: [String: Any] = ["connected": true, "status": "ready", "scene": "run", "heroReady": true,
                                          "target": ["heroId": "hero-7"], "world": ["roomId": "room-3"]]
            for (key, value) in changes { receipt[key] = value }
            return try HadesPackReadings.report(receipt, rewards: [:])?["scene"].map {
                try JSONDecoder().decode(WorkbenchState.Scene.self, from: JSONSerialization.data(withJSONObject: $0))
            }
        }
        XCTAssertEqual(try scene([:]), .init(phase: .ready, owners: ["hero": "hero-7", "room": "room-3"]))
        XCTAssertEqual(try scene(["scene": "house", "world": nil]), .init(phase: .ready, owners: ["hero": "hero-7"]))
        XCTAssertEqual(try scene(["scene": "loading", "status": "waiting", "heroReady": false, "target": nil, "world": nil]), .init(phase: .loading))
        XCTAssertEqual(try scene(["scene": "main_menu", "status": "waiting", "heroReady": false, "target": nil, "world": nil]), .init(phase: .menu))
        XCTAssertNil(try scene(["scene": "loading", "status": "waiting", "heroReady": false, "world": nil]), "an old Hero is still there")
        XCTAssertNil(try scene(["scene": "loading"]))
        XCTAssertNil(try scene(["scene": nil, "heroReady": false]), "an incomplete report")
        XCTAssertNil(try scene(["status": "waiting"]))
        XCTAssertNil(try scene(["heroReady": false]))
        XCTAssertNil(try scene(["connected": false]))
    }

    func testPackExitChoicesKeepPerDoorDefaultsAndOpaqueLease() throws {
        let targets: [[String: Any]] = [
            ["kind": "roomCategory", "id": "current", "acceptsReward": true],
            ["kind": "roomCategory", "id": "miniboss", "acceptsReward": true, "warning": "biome_depth_too_low"],
            ["kind": "roomCategory", "id": "story", "acceptsReward": true, "enabled": false, "reason": "no_room_route"],
            ["kind": "roomCategory", "id": "shop", "acceptsReward": false],
            ["kind": "reward", "id": "StackUpgrade", "warning": "a_new_rule"],
            ["kind": "reward", "id": "AresUpgrade", "warning": "biome_depth_too_low"],
            ["kind": "reward", "id": "ZeusUpgrade", "enabled": false, "reason": "god_limit"],
        ]
        let room: [String: Any] = ["doors": [
            ["doorToken": "old-door", "roomKind": "combat", "reward": "StackUpgrade", "rewardWarning": "room_no_reward", "targets": targets],
            ["doorToken": "installed-door", "roomKind": "combat", "reward": "AresUpgrade", "targets": targets,
             "activeLease": ["leaseToken": "exit:verified", "room": "current", "reward": "AresUpgrade"]],
        ]]
        let rewards: [String: [[String: Any]]] = ["olympian": [
            ["id": "ZeusUpgrade", "names": ["en": "Zeus", "zh-CN": "宙斯"]],
            ["id": "AresUpgrade", "names": ["en": "Ares", "zh-CN": "阿瑞斯"], "help": ["en": "War", "zh-CN": "战争"]]
        ], "pickup": [["id": "StackUpgrade", "names": ["en": "Pom", "zh-CN": "石榴"]]]]
        let projected = HadesPackReadings.exitControls(room, rewards: rewards)
        XCTAssertEqual(projected.doors["selected"] as? String, "old-door")
        let doors = try XCTUnwrap(projected.doors["choices"] as? [[String: Any]])
        let firstDoor = try XCTUnwrap(doors.first)
        XCTAssertEqual(firstDoor["id"] as? String, "old-door")
        XCTAssertEqual(firstDoor["names"] as? [String: String], ["en": "Exit 1", "zh-CN": "出口 1"])
        XCTAssertEqual(firstDoor["detailNames"] as? [String: [String]], ["en": ["Combat", "Pom"], "zh-CN": ["战斗", "石榴"]])
        let choices = try XCTUnwrap(projected.targets["choices"] as? [[String: Any]])
        let first = choices.filter { $0["group"] as? String == "old-door" }
        XCTAssertEqual(first.filter { $0["selected"] as? Bool == true }.map { $0["id"] as! String }, ["current>AresUpgrade"])
        let chosen = try XCTUnwrap(first.first { $0["id"] as? String == "current>AresUpgrade" })
        XCTAssertEqual(chosen["names"] as? [String: String], ["en": "Ares", "zh-CN": "阿瑞斯"])
        XCTAssertEqual(chosen["menu"] as? [String: String], ["en": "This Chamber", "zh-CN": "当前房间"])
        XCTAssertEqual(chosen["help"] as? [String: String], ["en": "War", "zh-CN": "战争"])
        // One submenu for each room type: any reward, the gods, then the others. A refused room or one without rewards is a single entry.
        XCTAssertEqual(first.map { $0["id"] as! String }, [
            "current>ZeusUpgrade", "current>AresUpgrade", "current>StackUpgrade",
            "miniboss", "miniboss>ZeusUpgrade", "miniboss>AresUpgrade", "miniboss>StackUpgrade", "story", "shop"])
        func choice(_ id: String) throws -> [String: Any] { try XCTUnwrap(first.first { $0["id"] as? String == id }) }
        func keys(_ id: String, _ field: String) throws -> [String]? {
            (try choice(id)[field] as? [[String: Any]])?.map { ($0["key"] as! String).replacingOccurrences(of: "hades.worldActions.unavailable.", with: "") }
        }
        XCTAssertEqual((try choice("miniboss")["names"] as? [String: String])?["en"], "Any Reward (Game Picks)")
        XCTAssertNil(try choice("miniboss")["section"])
        XCTAssertEqual((try choice("miniboss>AresUpgrade")["section"] as? [String: Any])?["key"] as? String, "hades.worldActions.gods")
        XCTAssertEqual((try choice("miniboss>StackUpgrade")["section"] as? [String: Any])?["key"] as? String, "hades.worldActions.rewards")
        XCTAssertNil(try choice("shop")["menu"]); XCTAssertNil(try choice("story")["menu"])
        // An allowed choice names each broken rule once. A refused one says why.
        XCTAssertEqual(try keys("miniboss>AresUpgrade", "warnings"), ["biome_depth_too_low"])
        XCTAssertEqual(try keys("miniboss>StackUpgrade", "warnings"), ["biome_depth_too_low", "native_ineligible"])
        XCTAssertEqual(try keys("current>AresUpgrade", "warnings"), ["room_no_reward", "biome_depth_too_low"])
        XCTAssertNil(try keys("miniboss>AresUpgrade", "detail")); XCTAssertNil(try keys("shop", "warnings"))
        XCTAssertEqual(try keys("miniboss>ZeusUpgrade", "detail"), ["god_limit"]); XCTAssertNil(try keys("miniboss>ZeusUpgrade", "warnings"))
        XCTAssertEqual(try choice("miniboss>ZeusUpgrade")["enabled"] as? Bool, false)
        XCTAssertEqual(try keys("story", "detail"), ["no_room_route"])
        let lease = try XCTUnwrap(choices.first { $0["group"] as? String == "installed-door" })
        XCTAssertEqual(lease["names"] as? [String: String], chosen["names"] as? [String: String])
        XCTAssertEqual(lease["menu"] as? [String: String], chosen["menu"] as? [String: String])
        XCTAssertEqual(lease["inputEnabled"] as? Bool, false)
        XCTAssertEqual(lease["latched"] as? Bool, true)
        let owner: [String: Any] = ["doorToken": "installed-door", "target": ["heroId": "hero"], "roomId": "room"]
        let cancel = try HadesPackReadings.exitRequest(owner.merging(["choice": lease["id"]!]) { _, v in v })
        XCTAssertEqual(cancel.command, "cancel_world_exit")
        XCTAssertEqual(cancel.params["leaseToken"] as? String, "exit:verified")
        XCTAssertEqual(cancel.params["doorToken"] as? String, "installed-door")
        XCTAssertNil(cancel.params["choice"])
        let apply = try HadesPackReadings.exitRequest(["doorToken": "old-door", "choice": "current>AresUpgrade"])
        XCTAssertEqual(apply.command, "apply_world_exit")
        XCTAssertEqual(apply.params["reward"] as? String, "AresUpgrade")
        let receipt: [String: Any] = ["connected": true, "world": room]
        func feedback(_ choice: String, _ door: String = "old-door") -> String? {
            HadesPackReadings.shortcutFeedback("toggle_world_exit", params: ["doorToken": door, "choice": choice], receipt: receipt)
        }
        // Undo and another reward for the same room act at once. Another room waits until the player leaves.
        XCTAssertEqual(feedback("cancel:exit:verified", "installed-door"), "completed")
        XCTAssertEqual(feedback("current>AresUpgrade"), "completed")
        XCTAssertEqual(feedback("combat>AresUpgrade"), "completed")
        XCTAssertEqual(feedback("miniboss>AresUpgrade"), "deferred")
        XCTAssertEqual(feedback("combat"), "deferred")
        XCTAssertEqual(feedback("current>AresUpgrade", "another-door"), "deferred")
        XCTAssertNil(feedback("cancel:"))
    }

    func testPackOccurrenceRetainsAndCancelsTheExactReportedLease() throws {
        var receipt = HadesPreferences.detached(HadesPreferences.defaults)
        receipt["connected"] = true
        receipt["heroReady"] = true
        receipt["target"] = ["heroId": "one"]
        receipt["world"] = ["roomId": "room-A", "occurrenceTargets": [
            ["id": "npc:Sisyphus", "sourceId": "Sisyphus"], ["id": "shop:Charon", "sourceId": "Charon"]
        ]] as [String: Any]
        var controls = HadesPackReadings.controls(receipt)
        XCTAssertEqual(controls["occurrenceChoice"]?["selected"] as? String, "npc:Sisyphus")
        XCTAssertEqual(controls["applyWorldOccurrence"]?["latched"] as? Bool, false)
        var world = try XCTUnwrap(receipt["world"] as? [String: Any])
        world["occurrence"] = ["target": "shop:Charon", "leaseToken": "lease-A"]
        receipt["world"] = world
        controls = HadesPackReadings.controls(receipt)
        XCTAssertEqual(controls["occurrenceChoice"]?["value"] as? String, "shop:Charon")
        XCTAssertEqual(controls["occurrenceChoice"]?["inputEnabled"] as? Bool, false)
        XCTAssertEqual(controls["applyWorldOccurrence"]?["latched"] as? Bool, true)
        let binding = try XCTUnwrap(controls["applyWorldOccurrence"]?["binding"] as? [String: Any])
        XCTAssertEqual(binding["leaseToken"] as? String, "lease-A")
        let cancel = HadesPackReadings.occurrenceRequest(binding.merging(["targetID": "shop:Charon"]) { _, v in v })
        XCTAssertEqual(cancel.command, "cancel_world_occurrence")
        XCTAssertNil(cancel.params["targetID"])
        XCTAssertEqual(cancel.params["leaseToken"] as? String, "lease-A")
        XCTAssertEqual(cancel.params["roomId"] as? String, "room-A")
        XCTAssertEqual(HadesPackReadings.occurrenceRequest(["targetID": "npc:Sisyphus"]).command, "apply_world_occurrence")
        XCTAssertEqual(HadesPackReadings.shortcutFeedback("toggle_world_occurrence", params: binding, receipt: receipt), "completed")
        XCTAssertEqual(HadesPackReadings.shortcutFeedback("toggle_world_occurrence", params: ["targetID": "npc:Sisyphus"], receipt: receipt), "deferred")
        receipt["heroReady"] = false
        XCTAssertNil(HadesPackReadings.controls(receipt)["applyWorldOccurrence"]?["binding"])
    }

    func testNativeFloat32SpeedContinuesExactPercentageShortcuts() throws {
        let module = URL(fileURLWithPath: try XCTUnwrap(ProcessInfo.processInfo.environment["MGT_HADES_PACK_FIXTURE_ROOT"]))
        let workbench = try JSONDecoder().decode(GamePackWorkbench.self, from: Data(contentsOf: module.appendingPathComponent("workbench.json")))
        let speedRow = try XCTUnwrap(workbench.speed)
        XCTAssertEqual(workbench.shortcuts?.speedPrecision, .float32)
        var preferences = HadesPreferences.defaults
        var coefficient = 1.0
        for expected in [1.1, 1.2] {
            let requested = speedRow.speedField.speedShortcutTarget(coefficient, decreasing: false)
            XCTAssertEqual(requested, expected)
            let params: [String: Any] = ["feature": "gameSpeed", "value": requested]
            preferences = try HadesPreferences.edit(preferences, action: .setFeature, params: params)
            XCTAssertEqual(preferences["gameSpeed"] as? Double, expected)
            // A legacy persisted widening of the same native Float normalizes
            // to the same shortest decimal without altering its native bits.
            var previous = preferences
            previous["gameSpeed"] = Double(Float(requested))
            XCTAssertEqual(try HadesPreferences.normalize(previous, HadesPreferences.versions.upperBound)["gameSpeed"] as? Double, expected)
            var receipt = HadesPreferences.detached(preferences)
            receipt["connected"] = true
            var fields = receipt["features"] as! [String: Any]
            func projected(actual: Float) -> [String: Any] {
                fields["gameSpeed"] = ["desired": Double(Float(requested)), "actual": Double(actual)]
                receipt["features"] = fields
                return ["connected": true,
                        "controls": HadesPackReadings.controls(receipt),
                        "shortcutFeedback": HadesPackReadings.shortcutFeedback("set_feature", params: params, receipt: receipt)!]
            }
            let actual = Float(requested)
            let report = projected(actual: actual)
            let control = try XCTUnwrap((report["controls"] as? [String: [String: Any]])?["gameSpeed"])
            XCTAssertEqual(control["value"] as? Double, expected)
            XCTAssertEqual((control["readback"] as? [String: Any])?["value"] as? Double, expected)
            let step = WorkbenchState.speedShortcutReceipt(report, controlID: "gameSpeed", requested: requested,
                singlePrecision: workbench.shortcuts?.speedPrecision == .float32, independent: false, awaitingRuntime: false)
            XCTAssertEqual(step.feedback, .completed)
            coefficient = try XCTUnwrap(step.effectiveSpeed)
            XCTAssertEqual(coefficient, expected)

            // Less than the former 1e-6 tolerance, but not the same native
            // value. No completion, success toast, or continuation.
            let other = projected(actual: actual.nextUp)
            XCTAssertEqual(other["shortcutFeedback"] as? String, "unconfirmed")
            let rejected = WorkbenchState.speedShortcutReceipt(other, controlID: "gameSpeed", requested: requested,
                singlePrecision: true, independent: false, awaitingRuntime: false)
            XCTAssertEqual(rejected.feedback, .unconfirmed)
            XCTAssertNil(rejected.effectiveSpeed)
        }
    }

    func testPackShortcutFeedbackUsesReceiptOwnerAndEffect() {
        var preferences = HadesPreferences.defaults
        preferences["resourceMultiplierEnabled"] = true
        var receipt = HadesPreferences.detached(preferences)
        let speedRequest: [String: Any] = ["feature": "gameSpeed", "value": 1]
        XCTAssertEqual(HadesPackReadings.shortcutFeedback("set_feature", params: speedRequest, receipt: receipt), "deferred")
        XCTAssertEqual(HadesPackReadings.controls(receipt)["gameSpeed"]?["readback"] as? [String: String], ["kind": "setting"])
        let request: [String: Any] = ["feature": "resourceMultiplierEnabled", "value": true]
        XCTAssertEqual(HadesPackReadings.shortcutFeedback("set_feature", params: request, receipt: receipt), "deferred")
        receipt["connected"] = true
        receipt["resourcesReady"] = true
        receipt["activeFeatures"] = ["resourceMultiplierEnabled": true]
        XCTAssertEqual(HadesPackReadings.shortcutFeedback("set_feature", params: request, receipt: receipt), "enabled")
        XCTAssertEqual(HadesPackReadings.controls(receipt)["resourceMultiplierEnabled"]?["active"] as? Bool, true)
        receipt["activeFeatures"] = ["resourceMultiplierEnabled": 0]
        XCTAssertNil(HadesPackReadings.controls(receipt)["resourceMultiplierEnabled"]?["active"])
        receipt["activeFeatures"] = ["resourceMultiplierEnabled": false]
        receipt["resourcesReady"] = false
        XCTAssertNil(HadesPackReadings.controls(receipt)["resourceMultiplierEnabled"]?["active"])
        receipt["resourcesReady"] = true
        XCTAssertEqual(HadesPackReadings.shortcutFeedback("set_feature", params: request, receipt: receipt), "unconfirmed")
        // An effect that is off without waiting for anything is a mismatch, not a wait.
        XCTAssertEqual(HadesPackReadings.controls(receipt)["resourceMultiplierEnabled"]?["dormant"] as? Bool, false)
        receipt["dormantFeatures"] = ["resourceMultiplierEnabled": true]
        XCTAssertEqual(HadesPackReadings.shortcutFeedback("set_feature", params: request, receipt: receipt), "deferred")
        XCTAssertEqual(HadesPackReadings.controls(receipt)["resourceMultiplierEnabled"]?["dormant"] as? Bool, true)
        receipt["connected"] = false
        XCTAssertEqual(HadesPackReadings.controls(receipt)["resourceMultiplierEnabled"]?["dormant"] as? Bool, false)
        receipt["connected"] = true
        var disabled = HadesPreferences.detached(HadesPreferences.defaults)
        let disable: [String: Any] = ["feature": "resourceMultiplierEnabled", "value": false]
        func offFeedback(_ source: [String: Any], independent: Bool = false) -> WorkbenchState.ShortcutFeedback {
            let report: [String: Any] = ["connected": source["connected"]!,
                "controls": HadesPackReadings.controls(source),
                "shortcutFeedback": HadesPackReadings.shortcutFeedback("set_feature", params: disable, receipt: source)!]
            return WorkbenchState.ShortcutFeedback.confirm(report, controlID: "resourceMultiplierEnabled",
                expectedToggle: false, independent: independent)
        }
        XCTAssertEqual(offFeedback(disabled, independent: true), .disabled)
        disabled["connected"] = true
        disabled["dormantFeatures"] = ["resourceMultiplierEnabled": true]
        XCTAssertNil(HadesPackReadings.controls(disabled)["resourceMultiplierEnabled"]?["active"])
        XCTAssertEqual(HadesPackReadings.controls(disabled)["resourceMultiplierEnabled"]?["dormant"] as? Bool, false)
        XCTAssertEqual(offFeedback(disabled), .deferred)
        disabled["resourcesReady"] = true
        disabled["activeFeatures"] = ["resourceMultiplierEnabled": true]
        XCTAssertEqual(offFeedback(disabled), .unconfirmed)
        disabled["activeFeatures"] = [:] as [String: Any]
        XCTAssertEqual(offFeedback(disabled), .unconfirmed)
        disabled["activeFeatures"] = ["resourceMultiplierEnabled": false]
        XCTAssertEqual(offFeedback(disabled), .disabled)
        XCTAssertEqual(offFeedback(receipt), .unconfirmed)
        XCTAssertEqual(HadesPackReadings.shortcutFeedback("set_feature", params: ["feature": "gameSpeed", "value": 1], receipt: receipt), "unconfirmed")
        var fields = receipt["features"] as! [String: Any]
        fields["gameSpeed"] = ["desired": 1.0, "actual": 0.75]
        receipt["features"] = fields
        XCTAssertEqual(HadesPackReadings.shortcutFeedback("set_feature", params: speedRequest, receipt: receipt), "unconfirmed")
        XCTAssertEqual((HadesPackReadings.controls(receipt)["gameSpeed"]?["readback"] as? [String: Any])?["value"] as? Double, 0.75)
        fields["gameSpeed"] = ["desired": 1.0, "actual": 1.0]
        receipt["features"] = fields
        XCTAssertEqual(HadesPackReadings.shortcutFeedback("set_feature", params: speedRequest, receipt: receipt), "completed")
        let effective = HadesPackReadings.controls(receipt)["gameSpeed"]?["readback"] as? [String: Any]
        XCTAssertEqual(effective?["kind"] as? String, "configured")
        XCTAssertEqual(effective?["value"] as? Double, 1)
    }

    func testPackSuccessfulHubWarningUsesExactHeroAndOwnedEffect() {
        let target = ["heroId": "hero-A"]
        var before: [String: Any] = ["scene": "house", "target": target, "connected": true,
            "traits": [
                ["instanceId": "equip", "name": "Keepsake", "canExpire": true],
                ["instanceId": "boon", "name": "Boon", "canExpire": true],
            ]]
        let after: [String: Any] = ["connected": true, "target": target]
        func warning(_ command: String, _ params: [String: Any], receipt: [String: Any]? = nil) -> String? {
            HadesPackReadings.successWarning(command, params: params.merging(["target": target]) { a, _ in a },
                                            before: before, receipt: receipt ?? after, isEquipment: { $0 == "Keepsake" })
        }
        XCTAssertEqual(warning("set_value", ["field": "health"]), "hades.warning.runOwnedReset")
        before["healthLocked"] = true
        XCTAssertNil(warning("set_value", ["field": "maxHealth"]))
        XCTAssertEqual(warning("spawn_reward", [:]), "hades.warning.spawnedRewardReset")
        XCTAssertNil(warning("spawn_reward", ["roomId": "run-room"]))
        XCTAssertNil(warning("add_trait", ["trait": "Keepsake"]))
        XCTAssertEqual(warning("add_trait", ["trait": "Boon"]), "hades.warning.runOwnedReset")
        XCTAssertNil(warning("set_trait_level", ["instanceId": "equip"]))
        XCTAssertEqual(warning("set_trait_level", ["instanceId": "boon"]), "hades.warning.runOwnedReset")
        XCTAssertNil(warning("set_trait_uses", ["instanceId": "equip", "uses": 0]))
        XCTAssertEqual(warning("set_trait_uses", ["instanceId": "equip", "uses": 2]), "hades.warning.runOwnedReset")
        XCTAssertNil(warning("remove_trait", ["instanceId": "missing"]))
        XCTAssertNil(warning("gain_resource", ["resource": "Money"], receipt: ["connected": true, "target": ["heroId": "hero-B"]]))
        before["scene"] = "run"
        XCTAssertNil(warning("gain_resource", ["resource": "Money"]))
    }

    func testPermanentResourceStateBelongsToTheLoadedSaveNotTheActiveHero() {
        var receipt = HadesPreferences.detached(HadesPreferences.defaults)
        receipt["connected"] = true
        receipt["resourcesReady"] = true
        receipt["resources"] = ["Gems": 0, "LockKeys": 3, "Money": 90]
        receipt["resourceLocks"] = ["Gems": 0, "SuperGems": 5]
        let projected = HadesPackReadings.permanentResources(receipt)
        XCTAssertEqual(projected, ["Gems": .init(amount: 0, lockedAt: 0),
                                   "LockKeys": .init(amount: 3, lockedAt: nil)])
        let unbound = (HadesPackReadings.controls(receipt)["permanentResources"]?["resource"] as? [String: Any])?["items"] as? [String: [String: Any]]
        XCTAssertEqual(unbound?["Gems"]?["value"] as? Double, 0)
        XCTAssertNil(unbound?["Gems"]?["binding"])
        XCTAssertNil(unbound?["Gems"]?["locked"])
        XCTAssertNotNil(unbound?["Gems"]?["issue"])
        receipt["resourceOwnerToken"] = "loaded-save"
        let observed = (HadesPackReadings.controls(receipt)["permanentResources"]?["resource"] as? [String: Any])?["items"] as? [String: [String: Any]]
        XCTAssertEqual(observed?["Gems"]?["binding"] as? [String: String], ["expectedResourceOwner": "loaded-save"])
        XCTAssertEqual(observed?["Gems"]?["locked"] as? Bool, true)
        XCTAssertEqual(observed?["Gems"]?["active"] as? Bool, true)
        XCTAssertEqual(observed?["Gems"]?["value"] as? Double, 0)
        receipt["resources"] = ["Gems": 1, "LockKeys": 3]
        let pending = (HadesPackReadings.controls(receipt)["permanentResources"]?["resource"] as? [String: Any])?["items"] as? [String: [String: Any]]
        XCTAssertEqual(pending?["Gems"]?["locked"] as? Bool, true)
        XCTAssertEqual(pending?["Gems"]?["active"] as? Bool, false)
        receipt["resourcesReady"] = false
        receipt["scene"] = "main_menu"
        let menu = (HadesPackReadings.controls(receipt)["permanentResources"]?["resource"] as? [String: Any])?["items"] as? [String: [String: Any]]
        XCTAssertEqual(Set((menu ?? [:]).keys), ["Gems", "SuperGems"])
        for item in (menu ?? [:]).values {
            XCTAssertEqual(item["locked"] as? Bool, true)
            XCTAssertEqual(item["active"] as? Bool, false)
            XCTAssertNil(item["value"])
            XCTAssertNil(item["binding"])
            XCTAssertEqual((item["issue"] as? [String: String])?["key"], "hades.error.resourcesNotReady")
        }
        receipt["scene"] = "unknown"
        receipt["lastRuntimeObservation"] = ["resources": ["Gems": 0]]
        XCTAssertTrue(HadesPackReadings.permanentResources(receipt).isEmpty)
        let previous = (HadesPackReadings.controls(receipt)["permanentResources"]?["resource"] as? [String: Any])?["items"] as? [String: [String: Any]]
        XCTAssertEqual(previous?["Gems"]?["value"] as? Double, 0)
        XCTAssertEqual((previous?["Gems"]?["issue"] as? [String: String])?["key"], "hades.error.resourcesNotReady")
        XCTAssertNil(previous?["Gems"]?["locked"])
        XCTAssertNil(previous?["Gems"]?["active"])
    }

    func testTightDeadlineLockFollowsTheObservedCountdown() throws {
        var saved = HadesPreferences.defaults
        func issue(_ row: [String: Any]?) -> String? { (row?["issue"] as? [String: String])?["key"] }
        func controls(_ receipt: HadesPreferences.Fields) -> (time: [String: Any]?, lock: [String: Any]?) {
            let all = HadesPackReadings.controls(receipt)
            return (all["biomeTime"], all["biomeTimeLock"])
        }
        var offline = controls(HadesPreferences.detached(saved))
        XCTAssertNil(offline.time?["value"])
        XCTAssertEqual(issue(offline.time), "hades.error.notConnected")
        XCTAssertEqual(issue(offline.lock), "hades.error.notConnected")

        func live(_ time: Double?, frozen: Bool, active: Bool) -> HadesPreferences.Fields {
            saved["freezeTightDeadline"] = frozen
            var receipt = HadesPreferences.detached(saved)
            receipt["connected"] = true
            receipt["heroReady"] = true
            receipt["target"] = ["heroId": "first"]
            receipt["metricOwner"] = "run"
            receipt["biomeTime"] = time
            receipt["activeFeatures"] = ["freezeTightDeadline": active]
            receipt["dormantFeatures"] = ["freezeTightDeadline": frozen && !active]
            return receipt
        }
        // Without the Pact condition there is no reading, never an invented zero.
        var row = controls(live(nil, frozen: false, active: false))
        XCTAssertNil(row.time?["value"])
        XCTAssertEqual(issue(row.time), "hades.biomeTime.inactive")
        XCTAssertEqual(issue(row.lock), "hades.biomeTime.inactive")
        row = controls(live(31.5, frozen: false, active: false))
        XCTAssertEqual(row.time?["value"] as? Double, 31.5)
        XCTAssertNil(issue(row.time))
        XCTAssertNotNil(row.time?["binding"])
        XCTAssertEqual(row.lock?["value"] as? Bool, false)
        XCTAssertNil(issue(row.lock))
        row = controls(live(31.5, frozen: true, active: true))
        XCTAssertEqual(row.lock?["active"] as? Bool, true)
        // An expired countdown accepts time again but cannot be frozen there.
        row = controls(live(-4, frozen: false, active: false))
        XCTAssertNil(issue(row.time))
        XCTAssertEqual(issue(row.lock), "hades.biomeTime.expired")
        // A saved freeze waits for the next countdown and can always be released.
        for time in [nil, -4] as [Double?] {
            row = controls(live(time, frozen: true, active: false))
            XCTAssertEqual(row.lock?["value"] as? Bool, true)
            XCTAssertEqual(row.lock?["active"] as? Bool, false)
            XCTAssertEqual(row.lock?["dormant"] as? Bool, true)
            XCTAssertNil(issue(row.lock))
        }
        saved["freezeTightDeadline"] = true
        offline = controls(HadesPreferences.detached(saved))
        XCTAssertEqual(offline.lock?["value"] as? Bool, true)
        XCTAssertEqual(offline.lock?["active"] as? Bool, false)
        XCTAssertNil(issue(offline.lock))
    }

    func testMetricLockReceiptsAndReleasePreserveTheConfiguredValue() throws {
        for id in HadesPreferences.metricFeatures {
            let gate = id + "Locked", lock = id + "Lock"
            let target: Double = id == "dashBonus" ? 3 : 1.5
            let saved = try HadesPreferences.edit(HadesPreferences.defaults, action: .setFeature,
                                                   params: ["feature": id, "value": target])
            var receipt = HadesPreferences.detached(saved)
            func control() -> [String: Any]? { HadesPackReadings.controls(receipt)[lock] }
            XCTAssertEqual(control()?["value"] as? Bool, true, id)
            XCTAssertEqual(control()?["active"] as? Bool, false, id)
            receipt["connected"] = true
            receipt["heroReady"] = true
            XCTAssertEqual(control()?["active"] as? Bool, false, id)
            receipt["activeFeatures"] = [gate: true]
            XCTAssertEqual(control()?["active"] as? Bool, true, id)
            receipt["dormantFeatures"] = [gate: true]
            XCTAssertEqual(control()?["active"] as? Bool, false, id)
            let released = try HadesPreferences.edit(saved, action: .setFeature, params: ["feature": gate, "value": false])
            XCTAssertEqual((released[id] as? NSNumber)?.doubleValue, target)
            XCTAssertEqual(released[gate] as? Bool, false)
            XCTAssertThrowsError(try HadesPreferences.edit(released, action: .setFeature, params: ["feature": gate, "value": 1]))
        }
    }

    func testOfflineCatalogAndLegacyPreferenceFactors() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mgt-hades-workbench-percent-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = URL(fileURLWithPath: try XCTUnwrap(ProcessInfo.processInfo.environment["MGT_XCTEST_ROOT"]),
                       isDirectory: true)
        let matrix = root.appendingPathComponent("tests/fixtures/percent_migration_paths.tsv").path

        let combat: Set<String> = [
            "damageMultiplier", "incomingDamageMultiplier", "moveSpeedMultiplier", "attackSpeedMultiplier",
            "dashIntervalMultiplier", "enemyProjectileSpeedMultiplier", "enemyHealthMultiplier",
            "attackHitboxMultiplier", "specialHitboxMultiplier", "castDurationMultiplier",
            "chargeSpeedMultiplier", "castHitboxMultiplier", "dashSpeedMultiplier",
        ]
        let gains: Set<String> = ["moneyMultiplier", "resourceMultiplier"]
        let bonus: Set<String> = ["criticalBonus", "dodgeBonus"]
        let workbench = try declaredWorkbench()
        let metrics = workbench.sections.flatMap(\.groups).flatMap { group -> [GamePackWorkbench.Metric] in
            if case .metrics(let metrics, _) = group { return metrics }; return []
        }
        var fields: [String: TrainerPercentField] = [:]
        var specs: [String: GamePackWorkbench.Percent] = [:]
        var actions: [String: GamePackWorkbench.Action] = [:]
        var counts = Set<String>()
        for metric in metrics {
            let edit = try XCTUnwrap(metric.edit)
            actions[metric.id] = edit.action
            switch edit.bounds {
            case .count: counts.insert(metric.id)
            case .percent(let percent):
                specs[metric.id] = percent
                fields[metric.id] = try XCTUnwrap(percent.editor)
            }
            if let maximum = metric.maximumEdit {
                counts.insert(maximum.id)
                actions[maximum.id] = maximum.action
            }
        }
        let expectedToggles = ["moneyMultiplier": "moneyMultiplierEnabled", "resourceMultiplier": "resourceMultiplierEnabled"]
        var actualToggles: [String: String] = [:]
        for row in workbench.rows {
            if let multiplier = row.multiplier {
                specs[multiplier.id] = multiplier.percent
                fields[multiplier.id] = try XCTUnwrap(multiplier.percent.editor)
                actions[multiplier.id] = multiplier.action
                actualToggles[multiplier.id] = row.id
                XCTAssertEqual(multiplier.preset, 2)
                XCTAssertEqual(multiplier.resetTitle, "host.control.reset")
            }
        }
        XCTAssertEqual(actualToggles, expectedToggles)
        XCTAssertEqual(counts, ["dashBonus", "health", "maxHealth", "money", "rerolls", "godGauge", "biomeTime"])
        XCTAssertEqual(Set(fields.keys), combat.union(gains).union(bonus))
        let locked = combat.union(bonus).union(["dashBonus"])
        XCTAssertEqual(Set(metrics.compactMap { $0.lock?.id }),
                       Set(locked.map { $0 + "Lock" }).union(["healthLock", "moneyLock", "rerollsLock", "biomeTimeLock"]))
        for metric in metrics where locked.contains(metric.id) {
            let lock = try XCTUnwrap(metric.lock)
            XCTAssertEqual(lock.id, metric.id + "Lock")
            XCTAssertEqual(lock.action.live.params["feature"], .string(metric.id + "Locked"))
            XCTAssertEqual(lock.action.live.valueParam, "value")
            XCTAssertEqual(metric.resetTitle != nil, combat.contains(metric.id))
        }
        XCTAssertEqual(metrics.first(where: { $0.id == "godGauge" })?.feature, "fullGodGauge")
        let speedRow = try XCTUnwrap(workbench.speed)
        let speedField = speedRow.speedField
        actions[speedRow.id] = speedRow.action
        let hostSettings = Set(actions.filter { $0.value.live.command == "set_feature" }.keys)
        let workerSettings = HadesPreferences.featureKeys.subtracting(HadesPreferences.toggles).subtracting(HadesPreferences.metricGates).union(["gameSpeed"])
        XCTAssertEqual(hostSettings, workerSettings)
        XCTAssertEqual(hostSettings.subtracting(["dashBonus"]).subtracting(workerSettings), [])
        XCTAssertNotEqual(hostSettings.subtracting(["dashBonus"]), workerSettings)
        XCTAssertNotEqual(hostSettings, workerSettings.subtracting(["dashBonus"]))
        for (id, action) in actions {
            XCTAssertEqual(action.live.valueParam, "value")
            let name = action.live.command == "set_feature" ? "feature" : "field"
            XCTAssertEqual(action.live.params[name], .string(id))
        }
        for id in combat.union(gains).sorted() {
            let field = fields[id]!
            let minimum = gains.contains(id) ? 100 : 10
            let spec = try XCTUnwrap(specs[id])
            XCTAssertEqual(spec.reset, 1)
            XCTAssertFalse(spec.resetsToNative)
            let restore = field.display(try XCTUnwrap(spec.reset))
            XCTAssertTrue(restore == "100%" && field.reset == nil)
            let original = try field.parse(restore)
            XCTAssertTrue(original == 1)
            do { _ = try field.parse(""); XCTFail("\(id): blank silently restored") }
            catch TrainerPercentField.InputError.invalid {}
            for (text, encoded) in [(String(minimum), Double(minimum) / 100), ("100%", 1),
                                    ("150", 1.5), ("137.5555%", 1.375555), ("9999.99%", 99.9999), ("10000%", 100)] {
                let value = try field.parse(text)
                XCTAssertTrue(value == encoded, "\(id): \(text) encoded as \(value), expected \(encoded)")
                let roundTrip = try field.parse(field.editable(value))
                XCTAssertTrue(roundTrip == encoded, "\(id): a display round trip changed the factor")
            }
            let old: [(Double, String)] = [(2, "200%"), (100, "10000%")] + (combat.contains(id) ? [(0.5, "50%")] : [])
            for (encoded, display) in old {
                XCTAssertTrue(field.display(encoded) == display, "\(id): wrong legacy display for \(encoded)")
            }
            for text in ["\(minimum - 1)%", "10000.1%"] {
                do { _ = try field.parse(text); XCTFail("\(id): accepted \(text)") }
                catch TrainerPercentField.InputError.outsideRange {}
            }
            do { _ = try field.parse("2×"); XCTFail("\(id): accepted a legacy factor") }
            catch TrainerPercentField.InputError.legacyFactor(let correction) { XCTAssertTrue(correction == "200") }
        }
        for id in bonus {
            XCTAssertNil(specs[id]?.reset)
            XCTAssertEqual(specs[id]?.meaning, .addedPoints)
            let field = fields[id]!
            let increase = try field.parse("10")
            XCTAssertTrue(increase == 10 && 20 + increase == 30)
        }
        for id in ["fishingChance", "chaosGateChance"] {
            guard let row = workbench.rows.first(where: { $0.id == id }), case .percent(let spec) = row.kind else {
                XCTFail("missing declared probability \(id)"); continue
            }
            XCTAssertNil(spec.reset)
            XCTAssertTrue(spec.resetsToNative)
        }
        // Independent synthetic outcome checks; no real game or runtime dispatch.
        let stock = HadesPreferences.defaults
        for (valueID, toggleID) in expectedToggles {
            XCTAssertTrue((stock[valueID] as? NSNumber)?.doubleValue == 2 && stock[toggleID] as? Bool == false)
        }
        try checkUneditedFactors(stock, fields: fields, directory: directory)
        XCTAssertTrue(stock["fishingChance"] is NSNull)
        let chance = try HadesPreferences.edit(stock, action: .setFishingChance, params: ["chance": 0])
        XCTAssertTrue(chance["fishingChance"] as? Double == 0)
        let native = try HadesPreferences.edit(chance, action: .setFishingChance, params: ["chance": NSNull()])
        XCTAssertTrue(native["fishingChance"] is NSNull)
        let encoded = try fields["damageMultiplier"]!.parse("150%")
        let applied = try HadesPreferences.edit(stock, action: .setFeature,
                                                params: ["feature": "damageMultiplier", "value": encoded])
        XCTAssertTrue(applied["damageMultiplier"] as? Double == 1.5)
        do {
            _ = try HadesPreferences.edit(stock, action: .setFeature,
                                           params: ["feature": "damageMultiplier", "value": 150])
            XCTFail("hades: damageMultiplier accepted 150 instead of factor 1.5")
        } catch let error as WorkerFailure {
            XCTAssertTrue(error.code == "invalid_value")
        }
        let incoming = try fields["incomingDamageMultiplier"]!.parse("50%")
        let speed = try fields["attackSpeedMultiplier"]!.parse("200")
        let interval = try fields["dashIntervalMultiplier"]!.parse("150")
        let duration = try fields["castDurationMultiplier"]!.parse("80")
        let gain = try fields["moneyMultiplier"]!.parse("150")
        XCTAssertTrue(80 * 0.8 * incoming == 32 && 0.8 / speed == 0.4)
        XCTAssertTrue(interval * 2 == 3 && duration * 5 == 4)
        XCTAssertTrue((3 * gain).rounded(.toNearestOrAwayFromZero) == 5)
        var migrated = fields.filter { !bonus.contains($0.key) }
        migrated["gameSpeed"] = speedField
        // The old matrix's basis labels described the native field, not a UI
        // setting. Keep that independent native mapping and check the actual
        // Worker command owner above; the common renderer no longer embeds it.
        let nativeBasis = ["gameSpeed": "normal game time", "damageMultiplier": "outgoingDamage",
            "incomingDamageMultiplier": "incomingDamage", "moveSpeedMultiplier": "moveSpeed",
            "attackSpeedMultiplier": "inverseAttackPeriod", "dashIntervalMultiplier": "dashRecoveryInterval",
            "enemyProjectileSpeedMultiplier": "enemyProjectileSpeed", "enemyHealthMultiplier": "enemyHealth",
            "attackHitboxMultiplier": "attackHitbox", "specialHitboxMultiplier": "specialHitbox",
            "castDurationMultiplier": "castEffectDuration", "chargeSpeedMultiplier": "inverseChargeTime",
            "castHitboxMultiplier": "castDamageRadius", "dashSpeedMultiplier": "inverseDashTime", "moneyMultiplier": "eligibleObolGain",
            "resourceMultiplier": "eligiblePermanentResourceGain"]
        let matrixRows = try String(contentsOfFile: matrix, encoding: .utf8).split(separator: "\n").dropFirst()
            .map { $0.components(separatedBy: "\t") }.filter { $0[0] == "hades" && $0[1] == "workbench" }
        XCTAssertEqual(nativeBasis, Dictionary(uniqueKeysWithValues: matrixRows.map { ($0[2], $0[5]) }))
        try checkWorkbenchMatrix("hades", fields: migrated, matrixPath: matrix) { valid, message in
            if message.hasSuffix(": basis") {
                let id = String(message.split(separator: ":")[0].dropFirst("hades.".count))
                XCTAssertNotNil(nativeBasis[id])
                XCTAssertEqual(actions[id]?.live.params["feature"], .string(id))
            } else {
                XCTAssertTrue(valid, message)
            }
        }
        print("hades_workbench_percent_ok")
    }

    func testCommandFlags() throws {
        XCTAssertTrue(HadesCommand.setFeature.offlineIntent(connected: false))
        XCTAssertTrue(!HadesCommand.setFeature.offlineIntent(connected: true))
        XCTAssertTrue(!HadesCommand.setFeature.requiresTrustedTarget(connected: false))
        XCTAssertTrue(HadesCommand.setFeature.requiresTrustedTarget(connected: true))
        XCTAssertTrue(!HadesCommand.catalog.requiresTrustedTarget(connected: true))
        XCTAssertTrue(!HadesCommand.saveEditorOpen.requiresTrustedTarget(connected: true))
        XCTAssertTrue(HadesCommand.addTrait.requiresTrustedTarget(connected: false))
        XCTAssertTrue(HadesCommand.connect.timeout == 190.0)
        XCTAssertTrue(HadesCommand.loadProfile.timeout == 120.0)
        XCTAssertTrue(HadesCommand.setFeature.timeout == 55.0)
        XCTAssertTrue(HadesCommand.launch.timeout > 32.0)
        XCTAssertTrue(HadesCommand.launch.requiresTargetOwnership && HadesCommand.reloadPreferences.requiresTargetOwnership)
        XCTAssertTrue(HadesCommand.setFeature.requiresTargetOwnership && HadesCommand.loadProfile.requiresTargetOwnership)
        XCTAssertTrue(!HadesCommand.diagnostics.requiresTargetOwnership && !HadesCommand.addTrait.requiresTargetOwnership)
    }

    private func checkUneditedFactors(_ defaults: HadesPreferences.Fields, fields: [String: TrainerPercentField],
                                      directory: URL) throws {
        let preferences = VersionedDocumentStore(path: directory.appendingPathComponent("preferences.json"),
                                                 versions: HadesPreferences.versions)
        let profiles = HadesPreferences.profiles(in: directory.appendingPathComponent("profiles"))
        let factors: [String: (Double, String)] = [
            "damageMultiplier": (0.5, "50%"), "moneyMultiplier": (2, "200%"), "resourceMultiplier": (100, "10000%"),
        ]
        var original = defaults
        for (id, sample) in factors { original[id] = sample.0 }
        try preferences.save(["features": original]) // Seed the old factor representation directly.
        let originalPreferences = try Data(contentsOf: preferences.path)
        let loaded = try HadesPreferences.load(from: preferences)
        for (id, sample) in factors {
            XCTAssertTrue(loaded[id] as? Double == sample.0 && fields[id]!.display(sample.0) == sample.1)
        }
        let afterRead = try Data(contentsOf: preferences.path)
        XCTAssertTrue(afterRead == originalPreferences, "passive load rewrote preferences")
        _ = try profiles.save("Original", payload: loaded)
        _ = try profiles.save("Alternate", payload: defaults)
        let originalProfile = try Data(contentsOf: profiles.path("Original"))
        for (name, expected) in [("Original", original), ("Alternate", defaults), ("Original", original)] {
            let record = try profiles.load(name)
            let features = record["features"] as! HadesPreferences.Fields
            for id in factors.keys {
                XCTAssertTrue((features[id] as? NSNumber)?.doubleValue == (expected[id] as! NSNumber).doubleValue,
                             "profile switch changed the stored factor: " + id)
            }
        }
        let afterSwitch = try Data(contentsOf: profiles.path("Original"))
        XCTAssertTrue(originalProfile == afterSwitch, "passive profile switch rewrote the saved profile")
        try HadesPreferences.save(loaded, to: preferences)
        let afterSave = try Data(contentsOf: preferences.path)
        XCTAssertTrue(afterSave == originalPreferences, "saving untouched settings changed their representation")
        print("hades_unedited_preference_and_profile_factors_ok")
    }
}
