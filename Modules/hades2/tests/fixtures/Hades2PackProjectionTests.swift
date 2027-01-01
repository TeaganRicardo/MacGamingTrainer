import Foundation
import XCTest

extension FixtureContracts {
    private func packFields(_ raw: String) throws -> BackendFields {
        try Hades2PackWorkbench.inputFields(XCTUnwrap(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any]))
    }

    func testResourceLockNeedsCurrentOwnerAndExactResidentTarget() throws {
        var state = try packFields("""
        {"connected":true,"status":"ready","catalogGeneration":"G","hasCurrentRuntimeObservations":true,
         "metricOwnerScope":{"profile":{"token":"G:metric:profile:1"}},"capabilities":{"setResource":true},
         "desiredLocks":{"resources":{"Ash":7}},"residentDesiredLocks":{"resourceLocks":{"Ash":6}},
         "resources":[{"id":"Ash","name":"余烬","englishName":"Ash","count":7,"locked":true,"sortOrder":1,
                       "sectionId":"currencies","sectionTitle":"货币","englishSectionTitle":"Currencies"}]}
        """)
        var materials = Hades2PackMaterials()
        let pending = materials.observe(state, ownerToken: "100:start")
        XCTAssertEqual(pending.items["Ash"]?.locked, true)
        XCTAssertEqual(pending.items["Ash"]?.active, false)
        XCTAssertTrue(Hades2PackWorkbench.project(state, materials: pending)?.currentIssues?.contains { $0.id == "pendingLock.resource.Ash" } == true)
        state["residentDesiredLocks"] = .object(["resourceLocks": .object(["Ash": .integer(7)])])
        let matching = materials.observe(state, ownerToken: "100:start")
        XCTAssertEqual(matching.items["Ash"]?.active, true)
        XCTAssertFalse(Hades2PackWorkbench.project(state, materials: matching)?.currentIssues?.contains { $0.id == "pendingLock.resource.Ash" } == true)
        var rows = Hades2PackWorkbench.rows(state["resources"])
        rows[0]["count"] = .integer(6)
        state["resources"] = .array(rows.map(BackendValue.object))
        XCTAssertEqual(materials.observe(state, ownerToken: "100:start").items["Ash"]?.active, false)
        rows[0]["locked"] = .bool(false)
        state["resources"] = .array(rows.map(BackendValue.object))
        let selected = materials.observe(state, ownerToken: "100:start")
        XCTAssertEqual(selected.items["Ash"]?.locked, true)
        XCTAssertEqual(selected.items["Ash"]?.active, false)
        state["metricOwnerScope"] = .object(["profile": .object(["token": .string("old:metric:profile:1")])])
        XCTAssertTrue(materials.observe(state, ownerToken: "100:start").items.isEmpty)
    }

    func testDeclaredNumericAndResourceOwnership() throws {
        var state = try packFields("""
        {"connected":true,"status":"ready","scene":"run","version":"1","catalogGeneration":"G",
         "hasCurrentRuntimeObservations":true,"health":27,"maxHealth":50,"healthLocked":true,
         "metricOwnerScope":{"profile":{"token":"G:metric:profile:1"}},
         "workbenchMetricScope":{"hero":{"grant":"B4190CF2-A6B5-4499-A6A7-7DBDCB719CE1","phase":"eligibleOwner","token":"G:metric:hero:1","manaSupported":true,"primedManaSupported":true}},
         "desiredLocks":{"vitals":{"health":{"current":28,"max":50}}},"desiredFeatures":{"invincibility":true},
         "activeFeatures":{"invincibility":false},"featureSupport":{"gameSpeed":true},"gameSpeed":1.125,
         "runtimeDiagnostics":{"gameSpeedAppliedValue":1.0},"capabilities":{"setHealth":true,"setResource":true},
         "gatheringProbabilities":{"flora":0},"chaosGateProbability":null,
         "resources":[{"id":"Ash","name":"余烬","englishName":"Ash","count":0,"locked":false,"sortOrder":2,
           "sectionId":"currencies","sectionTitle":"货币","englishSectionTitle":"Currencies"},
           {"id":"Ore","name":"矿石","englishName":"Ore","count":7,"locked":false,"sortOrder":1,
            "sectionId":"mining","sectionTitle":"采矿","englishSectionTitle":"Mining"},
           {"id":"Money","name":"金币","englishName":"Gold","count":10}]}
        """)
        var materials = Hades2PackMaterials()
        let first = materials.observe(state, ownerToken: "100:start")
        let firstVersion = try XCTUnwrap(first.catalogVersion)
        let catalog = Hades2PackWorkbench.object(try XCTUnwrap(first.catalog))
        let items = Hades2PackWorkbench.rows(catalog["items"])
        let groups = Hades2PackWorkbench.rows(catalog["groups"])
        XCTAssertEqual(items.map { $0["id"] }, [.string("Ore"),.string("Ash")])
        XCTAssertEqual(groups.map { $0["id"] }, [.string("mining"),.string("currencies")])
        XCTAssertEqual(groups[0]["names"], .object(["en":.string("Mining"),"zh-CN":.string("采矿")]))
        XCTAssertEqual(groups[1]["names"], .object(["en":.string("Currencies"),"zh-CN":.string("货币")]))
        XCTAssertEqual(first.items["Ash"]?.value, .integer(0))
        XCTAssertNil(first.items["Money"])
        XCTAssertTrue(materials.admits("Ash", version: firstVersion, ownerToken: "100:start", profileToken: "G:metric:profile:1"))
        XCTAssertFalse(materials.admits("Ash", version: firstVersion, ownerToken: "101:start", profileToken: "G:metric:profile:1"))
        XCTAssertNil(materials.observe(state, ownerToken: "100:start").catalog)
        XCTAssertNotNil(materials.observe(state, ownerToken: "100:start", forceCatalog: true).catalog)
        // A forced directory read after an owner change may publish only
        // that owner's rows, never a cached directory from the old owner.
        var missing = state, isolated = materials
        missing["resources"] = .array([])
        let lost = isolated.observe(missing, ownerToken: "101:start", forceCatalog: true)
        XCTAssertNil(lost.catalog)
        XCTAssertNil(lost.catalogVersion)
        XCTAssertTrue(lost.items.isEmpty)
        XCTAssertNotEqual(isolated.observe(state, ownerToken: "100:start").catalogVersion, firstVersion)
        var accented = state, rows = Hades2PackWorkbench.rows(state["resources"])
        rows[0]["id"] = .string("Café")
        accented["resources"] = .array(rows.map(BackendValue.object))
        let composed = isolated.observe(accented, ownerToken: "100:start")
        rows[0]["id"] = .string("Cafe\u{301}")
        accented["resources"] = .array(rows.map(BackendValue.object))
        let decomposed = isolated.observe(accented, ownerToken: "100:start")
        XCTAssertNotEqual(composed.catalogVersion, decomposed.catalogVersion)
        XCTAssertFalse(isolated.admits("Café", version: decomposed.catalogVersion, ownerToken: "100:start",
                                       profileToken: "G:metric:profile:1"))

        let report = try XCTUnwrap(Hades2PackWorkbench.project(state, materials: first))
        XCTAssertEqual(report.controls["health"]?.value, .integer(27))
        XCTAssertEqual(report.controls["health"]?.maximum, .integer(50))
        XCTAssertEqual(report.controls["healthLock"]?.value, .bool(true))
        XCTAssertEqual(report.controls["healthLock"]?.active, false)
        XCTAssertEqual(report.currentIssues?.first(where: { $0.id == "pendingLock.vital.health" })?.title?.key,"hades2.vital.health")
        XCTAssertEqual(report.currentIssues?.first(where: { $0.id == "pendingLock.vital.health" })?.text.arguments,["28 / 50"])
        XCTAssertEqual(report.controls["invincibility"]?.value, .bool(true))
        XCTAssertEqual(report.controls["invincibility"]?.active, false)
        XCTAssertEqual(report.controls["gameSpeed"]?.readback?.value?.number, 1.0)
        // Saved multipliers are not themselves resident coefficients.
        state["damageMultiplier"] = .integer(2)
        state["moneyMultiplier"] = .integer(3)
        state["resourceMultiplier"] = .integer(4)
        state["metricApplied"] = .object(["damageMultiplier": .real(1.5), "resourceMultiplier": .integer(4)])
        let coefficients = try XCTUnwrap(Hades2PackWorkbench.project(state))
        XCTAssertEqual(coefficients.controls["damageMultiplier"]?.value?.number, 2)
        XCTAssertEqual(coefficients.controls["damageMultiplier"]?.readback?.value?.number, 1.5)
        XCTAssertEqual(coefficients.controls["moneyMultiplier"]?.readback?.kind, .configured)
        XCTAssertNil(coefficients.controls["moneyMultiplier"]?.readback?.value)
        XCTAssertEqual(coefficients.controls["resourceMultiplier"]?.readback?.value?.number, 4)
        var detachedCoefficients = state
        detachedCoefficients["connected"] = .bool(false)
        XCTAssertEqual(Hades2PackWorkbench.project(detachedCoefficients)?.controls["resourceMultiplier"]?.readback?.kind, .setting)
        XCTAssertNil(Hades2PackWorkbench.project(detachedCoefficients)?.controls["resourceMultiplier"]?.readback?.value)
        XCTAssertEqual(coefficients.controls["chaosGateProbability"]?.readback?.kind, .setting)

        XCTAssertEqual(report.controls["gatheringFlora"]?.value, .integer(0))
        XCTAssertEqual(report.controls["gatheringMining"]?.value, .null)
        XCTAssertEqual(report.controls["chaosGateProbability"]?.value, .null)
        state["health"] = .integer(28)
        XCTAssertEqual(Hades2PackWorkbench.project(state)?.controls["healthLock"]?.active, true)
        XCTAssertFalse(Hades2PackWorkbench.project(state)?.currentIssues?.contains { $0.id == "pendingLock.vital.health" } == true)
        // Real native fields preserve editor values, independently observed
        // coefficients, missing readbacks and non-relative probability/override values.
        let statIDs = ["castRadius","moveSpeed","sprintSpeed","dashSpeed","attackSpeed"]
        for id in statIDs {
            state["stats"] = .object([id:.object(["value":.integer(100),"observedPercent":.integer(130)])])
            XCTAssertEqual(Hades2PackWorkbench.project(state)?.controls[id]?.value,.integer(100))
            XCTAssertEqual(Hades2PackWorkbench.project(state)?.controls[id]?.readback?.value,.integer(130))
            state["stats"] = .object([id:.object(["value":.integer(100),"target":.integer(130),"observedPercent":.integer(130)])])
            XCTAssertEqual(Hades2PackWorkbench.project(state)?.controls[id]?.value,.integer(130))
            state["stats"] = .object([id:.object(["target":.integer(130),"observedPercent":.integer(130)])])
            XCTAssertNil(Hades2PackWorkbench.project(state)?.controls[id]?.value)
        }
        state["stats"] = .object(Dictionary(uniqueKeysWithValues: ["enemyProjectileSpeed","crit","dodge"].map {
            ($0,.object(["value":.integer(42),"target":.integer(100)]))
        }))
        for id in ["enemyProjectileSpeed","crit","dodge"] {
            XCTAssertEqual(Hades2PackWorkbench.project(state)?.controls[id]?.value,.integer(42))
            XCTAssertEqual(Hades2PackWorkbench.project(state)?.controls[id]?.readback?.kind, id == "crit" ? .setting : nil)
        }
        let heroToken = try XCTUnwrap(UUID(uuidString:"B4190CF2-A6B5-4499-A6A7-7DBDCB719CE1"))
        let sessionToken = try XCTUnwrap(UUID(uuidString:"D0EE7DC5-B708-45C0-AA19-4AA5D8A68C11"))
        state["health"] = nil
        XCTAssertNil(Hades2PackWorkbench.project(state)?.controls["healthLock"]?.issue)
        XCTAssertNil(Hades2PackWorkbench.project(state)?.controls["health"]?.issue)
        XCTAssertEqual(Hades2PackWorkbench.project(state)?.controls["health"]?.preEntry, .init(token: heroToken, phase: .eligibleOwner))
        state["spellCharge"] = .integer(7); state["spellChargeCost"] = .integer(15)
        XCTAssertEqual(Hades2PackWorkbench.project(state)?.controls["spellCharge"]?.detail?.arguments,["15"])
        XCTAssertEqual(Hades2PackWorkbench.project(state)?.controls["castRadius"]?.issue?.key,"hades2.stat.castUnavailable")
        XCTAssertEqual(Hades2PackWorkbench.project(state)?.controls["attackRange"]?.issue?.key,"hades2.stat.combatUnavailable")
        XCTAssertEqual(Hades2PackWorkbench.project(state)?.controls["dashInterval"]?.issue?.key,"hades2.stat.dashIntervalUnavailable")
        state["statSupport"] = .object(["castRadius":.bool(false)])
        XCTAssertEqual(Hades2PackWorkbench.project(state)?.controls["castRadius"]?.issue?.key,"hades2.workbench.unsupported")
        // A same-process, same-catalog profile switch must retire old drafts.
        XCTAssertEqual(first.items["Ash"]?.binding?["expectedResourceVersion"], .string(firstVersion))
        XCTAssertEqual(first.items["Ash"]?.binding?["expectedMetricOwner"], .string("G:metric:profile:1"))
        state["metricOwnerScope"] = .object(["profile":.object(["token":.string("G:metric:profile:2")])])
        let newProfile = materials.observe(state, ownerToken: "100:start")
        XCTAssertNotEqual(newProfile.catalogVersion, firstVersion)
        XCTAssertEqual(newProfile.catalog, first.catalog)
        XCTAssertFalse(materials.admits("Ash", version: firstVersion, ownerToken: "100:start", profileToken: "G:metric:profile:1"))
        XCTAssertFalse(materials.admits("Ash", version: newProfile.catalogVersion, ownerToken: "100:start", profileToken: "G:metric:profile:1"))
        XCTAssertTrue(materials.admits("Ash", version: newProfile.catalogVersion, ownerToken: "100:start", profileToken: "G:metric:profile:2"))
        XCTAssertEqual(newProfile.items["Ash"]?.binding?["expectedMetricOwner"], .string("G:metric:profile:2"))
        XCTAssertEqual(Hades2PackWorkbench.metricOwnerDomain("set_resource", params: ["resource":"Ash"]), "profile")
        XCTAssertEqual(Hades2PackWorkbench.metricOwnerDomain("lock_resource", params: ["resource":"Ash"]), "profile")
        XCTAssertEqual(Hades2PackWorkbench.metricOwnerDomain("set_resource", params: ["resource":"Money"]), "money")
        let replacement = materials.observe(state, ownerToken: "101:start")
        XCTAssertNotEqual(replacement.catalogVersion, newProfile.catalogVersion)
        XCTAssertNotNil(replacement.catalog)
        XCTAssertFalse(materials.admits("Ash", version: firstVersion, ownerToken: "101:start", profileToken: "G:metric:profile:1"))
        state["metricOwnerScope"] = nil
        XCTAssertTrue(materials.observe(state, ownerToken: "101:start").items.isEmpty)
        XCTAssertFalse(materials.admits("Ash", version: replacement.catalogVersion, ownerToken: "101:start", profileToken: "G:metric:profile:2"))
        let unverified = materials.observe(state, ownerToken: nil)
        XCTAssertTrue(unverified.items.isEmpty)
        state["resources"] = .array([])
        XCTAssertTrue(materials.observe(state, ownerToken: "101:start").items.isEmpty)
        XCTAssertFalse(materials.admits("Ash", version: replacement.catalogVersion, ownerToken: "101:start", profileToken: "G:metric:profile:2"))
        state["connected"] = .bool(false)
        let detached = try XCTUnwrap(Hades2PackWorkbench.project(state))
        XCTAssertNil(detached.controls["health"]?.value)
        XCTAssertNotNil(detached.controls["health"]?.issue)
        XCTAssertEqual(detached.controls["gameSpeed"]?.readback?.kind, .setting)
        state["connected"] = .bool(true); state["status"] = .string("waiting")
        XCTAssertEqual(Hades2PackWorkbench.project(state)?.waiting,false)
        state["connected"] = .bool(false); state["runtimeImageRequired"] = .bool(true)
        XCTAssertEqual(Hades2PackWorkbench.project(state)?.sessionIssues?["connect"]?.key,"hades2.status.runtimeImageRequired")
        XCTAssertFalse(Hades2PackWorkbench.declared(in:["hostCapabilities":["workbench":"workbench.json"]]))
        XCTAssertTrue(Hades2PackWorkbench.declared(in:["packSchemaVersion":1,"capabilities":["workbench":"workbench.json"]]))

        // The only stopped-installation grant is the ordinary default Hero.
        // It is not a synthetic health read or permission to mutate a PID.
        var pending = try packFields("""
        {"connected":false,"status":"not_running",
         "workbenchMetricScope":{"hero":{"grant":"B4190CF2-A6B5-4499-A6A7-7DBDCB719CE1","phase":"awaitingOwner"}},
         "desiredLocks":{}}
        """)
        let awaiting = try XCTUnwrap(Hades2PackWorkbench.project(pending))
        for id in ["health", "maxHealth", "healthLock", "mana", "maxMana", "manaLock", "armor", "armorLock", "primedMana", "primedManaLock"] {
            let control = try XCTUnwrap(awaiting.controls[id])
            XCTAssertEqual(control.preEntry, .init(token: heroToken, phase: .awaitingOwner), id)
            XCTAssertNil(control.value, id); XCTAssertNil(control.binding, id)
            XCTAssertNil(control.active, id); XCTAssertNil(control.issue, id)
        }
        for id in ["money", "rerolls", "crit", "moveSpeed", "elementFire", "biomeTime", "spellCharge"] {
            XCTAssertNil(awaiting.controls[id]?.preEntry, id)
            XCTAssertNotNil(awaiting.controls[id]?.issue, id)
        }
        pending = try packFields("""
        {"connected":true,"status":"ready","catalogGeneration":"G","hasCurrentRuntimeObservations":true,
         "capabilities":{"setHealth":false,"setMana":false,"setStats":true,"setResource":true},
         "workbenchMetricScope":{"hero":{"grant":"B4190CF2-A6B5-4499-A6A7-7DBDCB719CE1","phase":"eligibleOwner","token":"G:metric:hero:1","manaSupported":true,"primedManaSupported":true},
          "session":{"grant":"D0EE7DC5-B708-45C0-AA19-4AA5D8A68C11","phase":"eligibleOwner","token":"G:metric:session:2"}},
         "desiredLocks":{},"statSupport":{"crit":true},"statAvailable":{"crit":true},"money":10}
        """)
        let eligible = try XCTUnwrap(Hades2PackWorkbench.project(pending))
        for id in ["health", "maxHealth", "healthLock", "mana", "maxMana", "manaLock", "primedMana", "primedManaLock"] {
            let control = try XCTUnwrap(eligible.controls[id])
            XCTAssertEqual(control.preEntry, .init(token: heroToken, phase: .eligibleOwner), id)
            XCTAssertNil(control.value, id); XCTAssertNil(control.issue, id)
            XCTAssertEqual(control.binding?["expectedGeneration"], .string("G"), id)
            XCTAssertEqual(control.binding?["expectedMetricOwner"], .string("G:metric:hero:1"), id)
        }
        XCTAssertEqual(eligible.controls["crit"]?.value, .null)
        XCTAssertEqual(eligible.controls["crit"]?.readback?.kind, .setting)
        XCTAssertEqual(eligible.controls["crit"]?.preEntry, .init(token: sessionToken, phase: .eligibleOwner))
        XCTAssertNil(eligible.controls["critLock"]?.value, "untargeted probability cannot arm a native lock")
        XCTAssertEqual(eligible.controls["critLock"]?.preEntry, .init(token: sessionToken, phase: .eligibleOwner))
        XCTAssertEqual(eligible.controls["critLock"]?.binding?["expectedMetricOwner"], .string("G:metric:session:2"))
        XCTAssertEqual(eligible.controls["money"]?.value, .integer(10))
        XCTAssertNil(eligible.controls["money"]?.preEntry)
        XCTAssertNotNil(eligible.controls["money"]?.issue, "a reading without an exact scope is not mutation authority")

        pending["health"] = .integer(30); pending["maxHealth"] = .integer(80)
        pending["mana"] = .integer(30); pending["maxMana"] = .integer(90)
        pending["availableMana"] = .integer(45); pending["primedMana"] = .integer(45)
        pending["capabilities"] = .object(["setHealth":.bool(true),"setMana":.bool(true),"setPrimedMana":.bool(true),"setStats":.bool(true)])
        pending["stats"] = .object(["crit":.object(["value":.integer(42),"target":.integer(42)])])
        let ready = try XCTUnwrap(Hades2PackWorkbench.project(pending))
        XCTAssertEqual(ready.controls["health"]?.value, .integer(30))
        XCTAssertEqual(ready.controls["health"]?.maximum, .integer(80))
        XCTAssertEqual(ready.controls["maxHealth"]?.preEntry, .init(token: heroToken, phase: .eligibleOwner))
        XCTAssertEqual(ready.controls["healthLock"]?.value, .bool(false))
        XCTAssertEqual(ready.controls["healthLock"]?.preEntry, ready.controls["health"]?.preEntry)
        XCTAssertEqual(ready.controls["mana"]?.ceiling, .integer(45), "native unreserved capacity, not the maximum")
        XCTAssertEqual(ready.controls["primedMana"]?.value, .integer(45))
        XCTAssertEqual(ready.controls["primedMana"]?.ceiling, .integer(90))
        XCTAssertEqual(ready.controls["crit"]?.value, .integer(42))
        XCTAssertEqual(ready.controls["crit"]?.readback?.kind, .setting)
        XCTAssertEqual(ready.controls["critLock"]?.value, .bool(false))
        pending["recovery"] = .object(["outcome":.string("unconfirmed")])
        XCTAssertEqual(Hades2PackWorkbench.project(pending)?.controls["health"]?.preEntry, .init(token: heroToken, phase: .eligibleOwner))
        pending["runtimeOutcomeUnknown"] = .bool(true)
        XCTAssertNil(Hades2PackWorkbench.project(pending)?.controls["health"]?.preEntry)
        XCTAssertNil(Hades2PackWorkbench.project(pending)?.controls["health"]?.binding)
        XCTAssertNotNil(Hades2PackWorkbench.project(pending)?.controls["health"]?.issue)
    }

    func testEncodedWorkbenchMatchesReceiptFields() throws {
        let identity = WorkerConfiguration.identity
        let request = WorkerInvocation(id: "apply", command: "set_desired",
                                       params: ["feature": .string("invincibility"), "value": .bool(true)])
        let notice = WorkbenchState.ReceiptNotice(text: .init("hades2.receipt.failed", arguments: ["Action"]), tone: .warning)
        var input = try packFields("""
        {"connected":true,"status":"ready","scene":"run","catalogGeneration":"A",
         "desiredFeatures":{"invincibility":true},"activeFeatures":{"invincibility":true},"capabilities":{"setFeature":true},
         "profiles":[{"name":"配置"}],"shortcuts":null,"operation":"load","loadedProfile":1,
         "rewards":[{"id":"A","group":"exact","name":"祝福","englishName":"Boon","rarities":["Rare","Epic"]}]}
        """)
        input["gameSpeed"] = .real(-0.0)
        var cleanup = input
        cleanup["localCleanup"] = .string("unconfirmed")
        var materials = Hades2PackMaterials()
        for state: BackendFields in [input, cleanup, ["connected": .bool(false)], ["operation": .string("saved")]] {
            let observation = materials.observe(state, ownerToken: "test")
            let response = Hades2PackWorkbench.Response(reply: .init([:], scope: .process(42)), input: state,
                                                       materials: observation, request: request, notice: notice)
            let fields = try Hades2PackWorkbench.fields(state, materials: observation, request: request, notice: notice)
            let expected = try TypedWorkerReply(body: fields, target: .process(42)).encode(id: "apply", identity: identity)
            let actual = try response.encode(id: "apply", identity: identity)
            XCTAssertTrue(try BackendValue(TrainerJSON.object(with: expected)).sameWireIdentity(
                as: BackendValue(TrainerJSON.object(with: actual))))
        }
    }

    func testRarityListsStayOrderedAcrossExactAndChaosMenus() throws {
        let state = try packFields("""
        {"connected":true,"status":"ready","catalogGeneration":"A","nativeRarityOrder":["Common","Rare","Epic"],
         "rewards":[
          {"id":"A","group":"exact","rarities":["Rare","Epic"]},
          {"id":"B","group":"exact","rarities":["Epic","Rare"]},
          {"id":"C","group":"exact","rarities":["Rare","Epic"],"acquisitionMode":"chaosBlessing"},
          {"id":"D","group":"exact","rarities":["Rare"]},
          {"id":"E","group":"exact","rarities":[]}]}
        """)
        let report = try XCTUnwrap(Hades2PackWorkbench.project(state))
        let page = try JSONDecoder().decode(WorkbenchState.self, from: JSONEncoder().encode(report))
        let exact = try XCTUnwrap(page.controls["exactRarity"]?.variants)
        let blessing = try XCTUnwrap(page.controls["chaosRarity"]?.variants?["C"])
        let lists = try XCTUnwrap(page.lists)
        XCTAssertEqual(lists.count, 3)
        let shared = try XCTUnwrap(exact["A"]?.list)
        XCTAssertEqual(blessing.list, shared)
        XCTAssertNil(blessing.choices)
        XCTAssertNil(exact["A"]?.choices)
        XCTAssertEqual(lists[shared]?.map(\.id), ["Rare","Epic"])
        XCTAssertEqual(lists[try XCTUnwrap(exact["B"]?.list)]?.map(\.id), ["Epic","Rare"])
        XCTAssertEqual(lists[try XCTUnwrap(exact["D"]?.list)]?.map(\.id), ["Rare"])
        XCTAssertEqual(exact["D"]?.inputEnabled, false)
        XCTAssertEqual(exact["D"]?.value, .string("Rare"))
        XCTAssertEqual(exact["E"]?.omitted, true)
        XCTAssertNil(exact["E"]?.list)
    }

    func testSceneSelectionRechecksFacilityScope() throws {
        var state = try packFields("""
        {"connected":true,"status":"ready","catalogGeneration":"A",
         "facilityChoices":[{"id":"F","labelKey":"hades2.facility.title","scopeToken":"one"}]}
        """)
        let controls = try XCTUnwrap(Hades2PackWorkbench.project(state)?.controls)
        let request = try XCTUnwrap(controls["generateChamberFacility"]?.binding).mapValues(\.foundation)
            .merging(["facility":"F"]) { _, value in value }
        let command = "generate_chamber_facility"
        let native = try Hades2PackScenes.parameters(command, params: request, current: state)
        XCTAssertEqual(native.0, command)
        XCTAssertEqual(native.1["scopeToken"] as? String, "one")
        state["facilityChoices"] = .array([.object(["id": .string("F"), "labelKey": .string("hades2.facility.title"),
                                                  "scopeToken": .string("two")])])
        XCTAssertThrowsError(try Hades2PackScenes.parameters(command, params: request, current: state))
    }

    func testDeclaredAcquisitionEvidence() throws {
        var state = try packFields("""
        {"connected":true,"status":"ready","catalogGeneration":"A","capabilities":{"acquireExactReward":true,"acquireChaosPair":true},
         "nativeRarityOrder":["Common","Rare","Epic","Heroic"],
         "rewards":[
           {"id":"A","trait":"NativeA","name":"祝福甲","englishName":"Boon A","group":"exact","acquisitionMode":"ordinaryNative",
             "sourceGroup":{"id":"god","title":"众神","englishTitle":"Gods"},"rarities":["Rare","Epic"],"supportsLevel":true},
           {"id":"K","trait":"NativeK","name":"信物","englishName":"Keepsake","group":"exact","acquisitionMode":"keepsake",
             "sourceGroup":{"id":"equip","title":"装备","englishTitle":"Equipment"},"rarities":[],"supportsLevel":false},
           {"id":"Bless","trait":"BlessNative","name":"祝福","englishName":"Blessing","group":"exact","acquisitionMode":"chaosBlessing",
             "rarities":["Rare"],"supportsLevel":false},
           {"id":"Curse","trait":"CurseNative","name":"诅咒","englishName":"Curse","group":"exact","acquisitionMode":"chaosCurse"}]}
        """)
        let projection = Hades2PackAcquisition.project(state, ready: true)
        let c = projection.controls
        XCTAssertEqual(c["exactReward"]?.variants?["god"]?.choices?.map(\.id), ["A"])
        XCTAssertTrue(c["exactReward"]?.variants?["god"]?.choices?.first?.searchTerms?.contains("NativeA") == true)
        XCTAssertTrue(c["chaosBlessing"]?.choices?.first?.searchTerms?.contains("BlessNative") == true)
        XCTAssertEqual(c["exactRarity"]?.variants?["A"]?.selected, .string("Epic"))
        XCTAssertEqual(c["exactRarity"]?.variants?["K"]?.omitted, true)
        XCTAssertEqual(c["exactLevel"]?.variants?["K"]?.omitted, true)
        XCTAssertEqual(c["forceExactBoon"]?.allowedSubjects, ["K"])
        XCTAssertEqual(c["chaosRarity"]?.variants?["Bless"]?.value, .string("Rare"))
        let exact = try XCTUnwrap(c["acquireExactBoon"]?.binding).mapValues(\.foundation).merging(
            ["packGroup":"exact","source":"god","reward":"A","rarity":"Epic","level":8]) { _, new in new }
        let native = try Hades2PackAcquisition.parameters(command:"spawn_reward",params:exact,state:state)
        XCTAssertEqual(native["reward"] as? String, "A")
        XCTAssertEqual(native["level"] as? Int, 8)
        var cached = state
        cached["workbenchCatalogBrowsableOnly"] = .bool(true)
        let browseable = Hades2PackAcquisition.project(cached, ready:true).controls
        XCTAssertEqual(browseable["exactReward"]?.variants?["god"]?.choices?.map(\.id), ["A"])
        XCTAssertEqual(browseable["acquireExactBoon"]?.allowedSubjects, [])
        XCTAssertNil(browseable["acquireExactBoon"]?.binding)
        XCTAssertThrowsError(try Hades2PackAcquisition.parameters(command:"spawn_reward",params:exact,state:cached))
        // The actual live Worker projection separately identifies definitions
        // that the old browser could display after the scene retired.
        var report = WorkbenchState(connected:true, controls:c, lists:projection.lists)
        let sources = try XCTUnwrap(report.browseChoiceControl("exactSource"))
        XCTAssertEqual(Set(sources.choices!.map(\.id)), ["god","equip"])
        report.controls["exactReward"]?.variants?["god"]?.value = .string("A")
        report.controls["exactReward"]?.variants?["god"]?.minimum = .integer(9)
        report.controls["exactReward"]?.variants?["god"]?.inputEnabled = false
        report.controls["exactReward"]?.variants?["god"]?.choices?.append(.init(id:"run-only",names:["en":"Runtime instance"],repeatable:true))
        report.controls["exactReward"]?.variants?["god"]?.choices?[0].repeatable = true
        report.controls["exactReward"]?.variants?["god"]?.choices?[0].latched = true
        let staticTargets = try XCTUnwrap(report.browseChoiceControl("exactReward", parentIDs:Set(sources.choices!.map(\.id))))
        let god = try XCTUnwrap(staticTargets.variants?["god"])
        XCTAssertEqual(god.choices?.map(\.id), ["A"])
        XCTAssertNil(god.value)
        XCTAssertNil(god.minimum)
        XCTAssertNil(god.inputEnabled)
        XCTAssertNil(god.choices?.first?.repeatable)
        XCTAssertNil(god.choices?.first?.latched)
        XCTAssertNil(staticTargets.binding)
        XCTAssertNil(report.browseChoiceControl("exactRarity",parentIDs:["A"]))
        XCTAssertNil(report.browseChoiceControl("exactLevel",parentIDs:["A"]))
        XCTAssertNil(report.browseChoiceControl("exactReward",parentIDs:["retired-native-source"]))

        var bad = exact
        bad["rarity"] = "Heroic"
        XCTAssertThrowsError(try Hades2PackAcquisition.parameters(command:"spawn_reward",params:bad,state:state))
        bad = exact; bad["source"] = "equip"
        XCTAssertThrowsError(try Hades2PackAcquisition.parameters(command:"spawn_reward",params:bad,state:state))
        let force = try XCTUnwrap(c["forceExactBoon"]?.binding).mapValues(\.foundation).merging(
            ["packGroup":"forceExact","source":"equip","reward":"K"]) { _, new in new }
        XCTAssertEqual(try Hades2PackAcquisition.parameters(command:"spawn_reward",params:force,state:state)["force"] as? Bool,true)
        var extra = force; extra["level"] = 1
        XCTAssertThrowsError(try Hades2PackAcquisition.parameters(command:"spawn_reward",params:extra,state:state))
        let chaos = try XCTUnwrap(c["acquireChaosPair"]?.binding).mapValues(\.foundation).merging(
            ["blessing":"Bless","curse":"Curse","rarity":"Rare"]) { _, new in new }
        let pair = try Hades2PackAcquisition.parameters(command:"acquire_chaos_pair",params:chaos,state:state)
        XCTAssertEqual(pair["blessing"] as? String,"BlessNative")
        XCTAssertEqual(pair["curse"] as? String,"CurseNative")
        for (key, value) in [("runtimeOutcomeUnknown", BackendValue.bool(true)), ("catalogRevision", .integer(2)),
                             ("hasCurrentRuntimeObservations", .bool(false)), ("capabilities", .object([:]))] {
            var stale = state
            stale[key] = value
            XCTAssertThrowsError(try Hades2PackAcquisition.parameters(command:"spawn_reward",params:exact,state:stale), key)
            XCTAssertThrowsError(try Hades2PackAcquisition.parameters(command:"acquire_chaos_pair",params:chaos,state:stale), key)
        }
        var ambiguous = state
        let rows = Hades2PackWorkbench.rows(state["rewards"])
        ambiguous["rewards"] = .array((rows + [rows[0], rows[3]]).map(BackendValue.object))
        XCTAssertThrowsError(try Hades2PackAcquisition.parameters(command:"spawn_reward",params:exact,state:ambiguous))
        XCTAssertThrowsError(try Hades2PackAcquisition.parameters(command:"acquire_chaos_pair",params:chaos,state:ambiguous))
        state["catalogGeneration"] = .string("B")
        XCTAssertThrowsError(try Hades2PackAcquisition.parameters(command:"spawn_reward",params:exact,state:state))
        XCTAssertThrowsError(try Hades2PackAcquisition.parameters(command:"acquire_chaos_pair",params:chaos,state:state))
        state["connected"] = .bool(false)
        let detached = Hades2PackAcquisition.project(state, ready:false).controls
        XCTAssertNotNil(detached["exactReward"]?.variants?["god"]?.choices)
        XCTAssertNil(detached["acquireExactBoon"]?.binding)
    }

    func testDeclaredExitTargetsKeepRoomMenusAndWarnings() throws {
        let state = try packFields("""
        {"connected":true,"status":"ready","catalogGeneration":"A","capabilities":{"worldActions":true},
         "rewards":[{"id":"ZeusLikeDrop","name":"馈赠","englishName":"Gift","officialDescription":{"en":{"text":"About it"},"zh-CN":{"text":"说明"}}}],
         "occurrenceTargets":[{"id":"npc:Arachne","kind":"character","sourceId":"Arachne"},{"id":"shop:Charon","kind":"shop","sourceId":"Charon"}],
         "worldActions":{"occurrence":{"target":"npc:Arachne","leaseToken":"O","reason":"incompatible"},"exits":[
           {"doorToken":"d1","ordinal":1,"roomName":"F_Combat01","roomKind":"combat","reward":"ZeusLikeDrop","rewardWarning":"room_has_forced_reward","targets":[
             {"kind":"roomCategory","id":"combat","acceptsReward":true,"warning":"biome_depth_too_low"},
             {"kind":"roomCategory","id":"miniboss","acceptsReward":true,"warning":"biome_depth_too_low"},
             {"kind":"roomCategory","id":"story","acceptsReward":true,"enabled":false,"reason":"no_room_route"},
             {"kind":"roomCategory","id":"shop","acceptsReward":false},
             {"kind":"roomCategory","id":"X_Unknown01"},{"kind":"roomCategory","id":"X_Unknown02"},
             {"kind":"reward","id":"ZeusLikeDrop"},{"kind":"reward","id":"HeraUpgrade","warning":"biome_depth_too_low"},
             {"kind":"reward","id":"AresUpgrade","enabled":false,"reason":"god_limit"},
             {"kind":"reward","id":"NewDropA"},{"kind":"reward","id":"NewDropB"}]},
           {"doorToken":"d2","ordinal":2,"roomName":"F_Story01","roomKind":"story","reward":"Story","targets":[]},
           {"doorToken":"d3","ordinal":3,"exitKind":"shipWheel","wheelSide":"left","roomName":"O_Combat01","reward":"","targets":[]}]}}
        """)
        let c = Hades2PackScenes.project(state), prefix = "2:d1"
        let doors = try XCTUnwrap(c["worldExitDoor"]?.choices)
        XCTAssertEqual(doors[0].names?["en"], "Exit 1")
        XCTAssertEqual(doors[0].detailNames?["en"], ["Combat", "Gift"])
        XCTAssertEqual(doors[0].help, ["en": "About it", "zh-CN": "说明"])
        XCTAssertEqual(doors[1].detailNames?["en"]?.count, 1, "a story room does not name its reward twice")
        XCTAssertEqual(doors[2].detailNames?["en"], ["No Reward"])
        let choices = try XCTUnwrap(c["worldExitTarget"]?.choices)
        func choice(_ id: String) throws -> WorkbenchState.Choice { try XCTUnwrap(choices.first { $0.id == prefix + id }, id) }
        func codes(_ notes: [WorkbenchState.Text]?) -> [String]? { notes?.map { $0.key.replacingOccurrences(of: "hades2.worldActions.unavailable.", with: "") } }
        // One submenu for each room type: any reward, the gods, then the others. A refused room or one without rewards is a single entry.
        let rewards = [">HeraUpgrade", ">AresUpgrade", ">ZeusLikeDrop", ">NewDropA", ">NewDropB"]
        XCTAssertEqual(choices.map { String($0.id.dropFirst(prefix.count)) },
                       ["combat"] + rewards.map { "combat" + $0 } + ["miniboss"] + rewards.map { "miniboss" + $0 } + ["story", "shop", "X_Unknown01", "X_Unknown02"])
        XCTAssertEqual(try choice("combat>HeraUpgrade").menu?["en"], "Combat")
        XCTAssertEqual(try choice("combat").menu, try choice("combat>HeraUpgrade").menu)
        XCTAssertNil(try choice("combat").section)
        XCTAssertEqual(try choice("combat>HeraUpgrade").section, .init("hades2.worldActions.gods"))
        XCTAssertEqual(try choice("combat>ZeusLikeDrop").section, .init("hades2.worldActions.rewards"))
        XCTAssertNil(try choice("shop").menu); XCTAssertNil(try choice("story").menu)
        // The game's rules warn. Only what the game cannot build is refused.
        XCTAssertEqual(codes(try choice("miniboss>HeraUpgrade").warnings), ["biome_depth_too_low"])
        XCTAssertEqual(codes(try choice("combat>HeraUpgrade").warnings), ["room_has_forced_reward", "biome_depth_too_low"])
        XCTAssertEqual(codes(try choice("combat").warnings), ["biome_depth_too_low"])
        XCTAssertNil(try choice("combat>HeraUpgrade").detail); XCTAssertNil(try choice("shop").warnings)
        XCTAssertEqual(codes(try choice("miniboss>AresUpgrade").detail), ["god_limit"])
        XCTAssertNil(try choice("miniboss>AresUpgrade").warnings)
        XCTAssertEqual(try choice("miniboss>AresUpgrade").enabled, false)
        XCTAssertEqual(codes(try choice("story").detail), ["no_room_route"])
        // The default edits the reward of the room that the exit holds, in the order the game offers.
        XCTAssertEqual(choices.filter { $0.selected == true }.map(\.id), [prefix + "combat>HeraUpgrade"])
        // Rooms and rewards without a name stay apart.
        XCTAssertNotEqual(try choice("X_Unknown01").names, try choice("X_Unknown02").names)
        XCTAssertEqual(try choice("combat>NewDropA").detailNames?["en"], ["NewDropA"])
        XCTAssertNil(try choice("combat>ZeusLikeDrop").detailNames)
        let targets = try XCTUnwrap(c["worldOccurrenceTarget"]?.choices)
        XCTAssertEqual(targets.map(\.section), [.init("hades2.occurrence.characters"), .init("hades2.occurrence.shop")])
        XCTAssertEqual(targets[0].warnings, [.init("hades2.occurrence.badge.incompatible")])
        XCTAssertNil(targets[0].detail); XCTAssertNotNil(targets[0].help)
        XCTAssertEqual(c["applyNextOccurrence"]?.button?.key, "host.cancel")
        let cancel = try XCTUnwrap(c["applyNextOccurrence"]?.binding).mapValues(\.foundation)
            .merging(["target":"npc:Arachne"]) { _, value in value }
        let native = try Hades2PackScenes.parameters("apply_world_occurrence", params: cancel, current: state)
        XCTAssertEqual(native.0, "cancel_world_occurrence")
        XCTAssertEqual(native.1["leaseToken"] as? String, "O")
        XCTAssertEqual(try JSONDecoder().decode([WorkbenchState.Choice].self, from: JSONEncoder().encode(choices)), choices)
    }

    func testHammerLegendaryRarityReachesWorker() throws {
        let state = try packFields("""
        {"connected":true,"status":"ready","catalogGeneration":"A","capabilities":{"traitMutation":true},
         "currentRunTraits":[{"generationId":"A","runId":"run","instanceId":"i1","name":"LobAmmoTrait","family":"hammer",
           "level":1,"sameNameCount":1,"rarity":"Common","displayName":"Hammer","englishName":"Hammer",
           "rarityCapability":"setExact","availableRarities":["Common","Legendary"]}]}
        """)
        let controls = Hades2PackScenes.project(state)
        let subject = try XCTUnwrap(controls["currentRunTrait"]?.choices?.first?.id)
        let variant = try XCTUnwrap(controls["traitRarity"]?.variants?[subject])
        XCTAssertEqual(variant.selected, .string("Legendary"))
        let binding = try XCTUnwrap(controls["set_trait_rarity"]?.binding).mapValues(\.foundation)
        let selected = binding.merging(["subject": subject, "rarity": "Legendary"]) { _, value in value }
        let (command, params) = try Hades2PackScenes.parameters("set_trait_rarity", params: selected, current: state)
        XCTAssertEqual(command, "set_trait_rarity")
        let mutation = try Hades2CommandValidation.valueMutation(.setTraitRarity, params: params, requestID: "hammer")
        XCTAssertEqual(mutation.wireParams["rarity"] as? String, "Legendary")
        XCTAssertEqual(mutation.wireParams["requestId"] as? String, "hammer")
        XCTAssertThrowsError(try Hades2PackScenes.parameters(command,
            params: selected.merging(["rarity": "Epic"]) { _, value in value }, current: state))
        for invalid in [["family": "olympianHermes"], ["rarity": "Duo"]] {
            XCTAssertThrowsError(try Hades2CommandValidation.valueMutation(.setTraitRarity,
                params: params.merging(invalid) { _, value in value }, requestID: "unsupported"))
        }
        XCTAssertThrowsError(try Hades2Preferences.applying(.setBoonRarityDesired,
            ["target": "Legendary", "forceLegendary": false, "forceDuo": false], to: [:]))
    }

    func testDeclaredWorldAndTraitOwners() throws {
        var state = try packFields("""
        {"connected":true,"status":"ready","catalogGeneration":"A","capabilities":{"worldActions":true,"traitMutation":true},
         "worldActions":{"exits":[
           {"doorToken":"d1","ordinal":1,"roomName":"current","targets":[{"kind":"roomCategory","id":"current","acceptsReward":true},{"kind":"reward","id":"Boon"}],
             "activeLease":{"room":"current","reward":"Boon","leaseToken":"L"}},
           {"doorToken":"d2","ordinal":2,"roomName":"current","targets":[{"kind":"roomCategory","id":"current","acceptsReward":true},{"kind":"reward","id":"Boon"}]}]},
         "currentRunTraits":[{"generationId":"g","runId":"run","instanceId":"i1","name":"Trait","family":"temporary",
           "level":3,"sameNameCount":2,"rarity":"Rare","displayName":"祝福","englishName":"Boon",
           "linkedTrait":"NativeLinkedEffect","linkedDisplayName":"关联效果","linkedEnglishName":"Linked Effect",
           "sourceName":"来源","sourceEnglishName":"Source","sourceGroup":{"id":"group","title":"分组","englishTitle":"Group"},
           "levelCapability":"increaseOne","rarityCapability":"setExact","availableRarities":["Rare","Epic"],
           "remainingUses":3,"canSetRemainingUses":true,"canExpire":true,"removalCapability":"singleInstanceForce"}]}
        """)
        let c = Hades2PackScenes.project(state)
        let choices = try XCTUnwrap(c["worldExitTarget"]?.choices)
        let one = try XCTUnwrap(choices.first(where:{$0.group=="d1" && $0.selected == true}))
        let two = try XCTUnwrap(choices.first(where:{$0.group=="d2" && $0.selected == true}))
        XCTAssertEqual(one.latched,true)
        XCTAssertEqual(two.latched,false)
        XCTAssertEqual(two.button?.key, "host.control.apply")
        let binding = try XCTUnwrap(c["applyWorldExit"]?.binding).mapValues(\.foundation)
        let cancel = binding.merging(["doorToken":"d1","selection":one.id]) {_,new in new}
        let admitted = try Hades2PackScenes.parameters("apply_world_exit",params:cancel,current:state)
        XCTAssertEqual(admitted.0,"cancel_world_exit")
        XCTAssertEqual(admitted.1["leaseToken"] as? String,"L")
        XCTAssertThrowsError(try Hades2PackScenes.parameters("apply_world_exit",params:binding.merging(["doorToken":"d2","selection":one.id]){_,n in n},current:state))
        let mounted = try XCTUnwrap(c["currentRunTrait"]?.choices?.first)
        XCTAssertEqual(mounted.names,["en":"Boon","zh-CN":"祝福"])
        XCTAssertEqual(mounted.sectionNames,["en":"Group","zh-CN":"分组"])
        XCTAssertEqual(Set(mounted.searchTerms ?? []),["Trait","NativeLinkedEffect","关联效果","Linked Effect","来源","Source"])
        XCTAssertEqual(try JSONDecoder().decode(WorkbenchState.Choice.self, from: JSONEncoder().encode(mounted)),mounted)
        let subject = mounted.id
        XCTAssertNil(WorkbenchState(connected:true,controls:c).browseChoiceControl("currentRunTrait"))
        XCTAssertNil(WorkbenchState(connected:true,controls:c).browseChoiceControl("worldExitTarget"))

        // Core owns the retained choice. Workers declare native identity and
        // defaults only; rebuilding an apply/cancel plan must not replace it.
        let doorOwner = try XCTUnwrap(c["worldExitDoor"]?.selectionOwner)
        let traitOwner = try XCTUnwrap(c["currentRunTrait"]?.selectionOwner)
        XCTAssertNotNil(doorOwner["doors"])
        XCTAssertEqual(traitOwner["run"], .string("run"))
        let sourceTraits = Hades2PackWorkbench.rows(state["currentRunTraits"])
        var edited = state, sameTrait = sourceTraits[0]
        sameTrait["level"] = .integer(4)
        edited["currentRunTraits"] = .array([.object(sameTrait)])
        XCTAssertTrue(WorkbenchState.Control.sameBinding(traitOwner, Hades2PackScenes.project(edited)["currentRunTrait"]?.selectionOwner))
        var otherRun = sameTrait
        otherRun["runId"] = .string("different")
        edited["currentRunTraits"] = .array([.object(sameTrait), .object(otherRun)])
        XCTAssertNil(Hades2PackScenes.project(edited)["currentRunTrait"]?.selectionOwner)
        var changed = state
        changed["catalogGeneration"] = .string("B")
        let replacement = Hades2PackScenes.project(changed)
        XCTAssertFalse(WorkbenchState.Control.sameBinding(doorOwner, replacement["worldExitDoor"]?.selectionOwner))
        XCTAssertFalse(WorkbenchState.Control.sameBinding(traitOwner, replacement["currentRunTrait"]?.selectionOwner))
        XCTAssertEqual(c["worldExitDoor"]?.selected,.string("d1"))
        XCTAssertEqual(c["worldExitTarget"]?.selected,.string(one.id))

        XCTAssertEqual(c["traitLevel"]?.variants?[subject]?.minimum,.integer(4))
        let edit = try XCTUnwrap(c["set_trait_level"]?.binding).mapValues(\.foundation).merging(["subject":subject,"targetLevel":4]){_,n in n}
        XCTAssertEqual(try Hades2PackScenes.parameters("set_trait_level",params:edit,current:state).1["instanceId"] as? String,"i1")
        var rewardState = try packFields("""
        {"connected":true,"status":"ready","catalogGeneration":"G","capabilities":{"spawnReward":true,"specialChoice":true},
         "rewards":[{"id":"reward","group":"special","kind":"loot","name":"奖励","englishName":"Reward"},
                    {"id":"spell","group":"exact","kind":"trait","nativeChoice":true,"sourceId":"Source","nativeChoiceTitle":"弹框","nativeChoiceEnglishTitle":"Modal","acquisitionMode":"direct"}]}
        """)
        let rewards = Hades2PackScenes.project(rewardState)
        XCTAssertEqual(rewards["specialReward"]?.choices?.first(where:{$0.id=="reward"})?.repeatable,true)
        XCTAssertEqual(rewards["specialReward"]?.choices?.first(where:{$0.id=="native-choice:Source"})?.repeatable,false)
        XCTAssertEqual(rewards["specialReward"]?.choices?.first(where:{$0.id=="reward"})?.button?.key, "host.control.generate")
        XCTAssertEqual(rewards["specialReward"]?.choices?.first(where:{$0.id=="native-choice:Source"})?.button?.key, "host.control.open")
        let retired = try XCTUnwrap(WorkbenchState(connected:true,controls:rewards).browseChoiceControl("specialReward"))
        XCTAssertEqual(Set(retired.choices!.map(\.id)),["reward","native-choice:Source"])
        XCTAssertTrue(retired.choices!.allSatisfy {$0.repeatable == nil && $0.button == nil && $0.enabled == nil})
        XCTAssertNil(retired.binding)

        let spawn = try XCTUnwrap(rewards["spawnSpecial"]?.binding).mapValues(\.foundation).merging(
            ["packGroup":"special","selection":"reward"]) {_,new in new}
        XCTAssertEqual(try Hades2PackScenes.parameters("spawn_reward",params:spawn,current:rewardState).0,"spawn_reward")
        var unknown = rewardState
        unknown["runtimeOutcomeUnknown"] = .bool(true)
        XCTAssertThrowsError(try Hades2PackScenes.parameters("spawn_reward",params:spawn,current:unknown))
        rewardState["workbenchCatalogBrowsableOnly"] = .bool(true)
        let cachedRewards = Hades2PackScenes.project(rewardState)
        XCTAssertEqual(cachedRewards["specialReward"]?.choices?.count,2)
        XCTAssertTrue(cachedRewards["specialReward"]?.choices?.allSatisfy {$0.enabled != false && $0.repeatable != true} == true)
        XCTAssertNil(cachedRewards["spawnSpecial"]?.binding)
        XCTAssertThrowsError(try Hades2PackScenes.parameters("spawn_reward",params:spawn,current:rewardState))
        state["catalogGeneration"] = .string("B")
        XCTAssertThrowsError(try Hades2PackScenes.parameters("set_trait_level",params:edit,current:state))
        XCTAssertThrowsError(try Hades2PackScenes.parameters("apply_world_exit",params:cancel,current:state))
    }

    func testDeclaredShortcutReceipt() throws {
        var state = try packFields("""
        {"connected":true,"status":"ready","capabilities":{"setFeature":true},
         "desiredFeatures":{"invincibility":true},"activeFeatures":{"invincibility":false},
         "gameSpeed":1.125,"runtimeDiagnostics":{"gameSpeedAppliedValue":1.0},
         "lastAction":{"requestId":"old","outcome":"completed"}}
        """)
        let feature = WorkerInvocation(id:"now",command:"set_desired",params:["feature":.string("invincibility"),"value":.bool(true)])
        let speed = WorkerInvocation(id:"now",command:"set_desired",params:["feature":.string("gameSpeed"),"value":.real(1.125)])
        let generate = WorkerInvocation(id:"now",command:"generate_gathering",params:[:])
        let chaos = WorkerInvocation(id:"now",command:"acquire_chaos_pair",params:[:])
        XCTAssertEqual(Hades2PackWorkbench.shortcutFeedback(feature,state:state),"unconfirmed")
        XCTAssertEqual(Hades2PackWorkbench.shortcutFeedback(speed,state:state),"unconfirmed")
        XCTAssertEqual(Hades2PackWorkbench.shortcutFeedback(generate,state:state),"unconfirmed")
        XCTAssertEqual(Hades2PackWorkbench.shortcutFeedback(chaos,state:state),"unconfirmed")
        state["lastAction"] = .object(["requestId":.string("now"),"outcome":.string("accepted")])
        XCTAssertEqual(Hades2PackWorkbench.shortcutFeedback(generate,state:state),"deferred")
        XCTAssertEqual(Hades2PackWorkbench.shortcutFeedback(chaos,state:state),"deferred")
        state["lastAction"] = .object(["requestId":.string("now"),"outcome":.string("completed")])
        state["activeFeatures"] = .object(["invincibility":.bool(true)])
        state["runtimeDiagnostics"] = .object(["gameSpeedAppliedValue":.real(1.125)])
        XCTAssertEqual(Hades2PackWorkbench.shortcutFeedback(generate,state:state),"completed")
        XCTAssertEqual(Hades2PackWorkbench.shortcutFeedback(chaos,state:state),"completed")
        let relativeEdit = WorkerInvocation(id:"now",command:"set_stat",params:["stat":.string("attackSpeed"),"value":.integer(130)])
        state["stats"] = .object(["attackSpeed":.object(["value":.integer(130),"observedPercent":.integer(150)])])
        XCTAssertEqual(Hades2PackWorkbench.shortcutFeedback(relativeEdit,state:state),"completed")
        state["stats"] = .object(["attackSpeed":.object(["value":.integer(120),"observedPercent":.integer(150)])])
        XCTAssertEqual(Hades2PackWorkbench.shortcutFeedback(relativeEdit,state:state),"unconfirmed")
        let clear = WorkerInvocation(id:"now",command:"set_stat",params:["stat":.string("attackSpeed"),"locked":.bool(false),"preserveValue":.bool(false)])
        state["desiredLocks"] = .object(["stats":.object([:])])
        state["residentDesiredLocks"] = .object(["statLocks":.object([:])])
        state["stats"] = .object(["attackSpeed":.object(["value":.integer(100),"observedPercent":.integer(130),"locked":.bool(false)])])
        XCTAssertEqual(Hades2PackWorkbench.shortcutFeedback(clear,state:state),"completed")
        state["residentDesiredLocks"] = .object(["statLocks":.object(["attackSpeed":.integer(100)])])
        XCTAssertEqual(Hades2PackWorkbench.shortcutFeedback(clear,state:state),"unconfirmed")
        state["residentDesiredLocks"] = nil
        XCTAssertEqual(Hades2PackWorkbench.shortcutFeedback(clear,state:state),"unconfirmed")
        XCTAssertEqual(Hades2PackWorkbench.shortcutFeedback(feature,state:state),"enabled")
        XCTAssertEqual(Hades2PackWorkbench.shortcutFeedback(speed,state:state),"completed")
        let fields = try Hades2PackWorkbench.fields(state,request:speed)
        XCTAssertEqual(Hades2PackWorkbench.object(fields["workbench"])["shortcutFeedback"],.string("completed"))
        state["connected"] = .bool(false)
        XCTAssertEqual(Hades2PackWorkbench.shortcutFeedback(feature,state:state),"deferred")
        XCTAssertEqual(Hades2PackWorkbench.shortcutFeedback(speed,state:state),"deferred")
        let detachedFields = try Hades2PackWorkbench.fields(state,request:speed)
        let detachedPage = Hades2PackWorkbench.object(detachedFields["workbench"])
        let detachedSpeed = Hades2PackWorkbench.object(Hades2PackWorkbench.object(detachedPage["controls"])["gameSpeed"])
        XCTAssertEqual(detachedPage["shortcutFeedback"],.string("deferred"))
        XCTAssertEqual(detachedSpeed["value"],.real(1.125))
        XCTAssertEqual(detachedSpeed["readback"],.object(["kind":.string("setting")]))
        let off = WorkerInvocation(id:"off",command:"set_desired",params:["feature":.string("invincibility"),"value":.bool(false)])
        XCTAssertNil(Hades2PackWorkbench.shortcutFeedback(off,state:state))
        state["desiredFeatures"] = .object(["invincibility":.bool(false)])
        XCTAssertEqual(Hades2PackWorkbench.shortcutFeedback(off,state:state),"disabled")
        // set_desired may save OFF successfully after the resident refused it.
        // Run the Worker projection and Core classifier on that exact reply.
        var liveOff = state
        liveOff["connected"] = .bool(true)
        liveOff["preferenceApplyError"] = .string("refused")
        func offFeedback(_ source: BackendFields) throws -> WorkbenchState.ShortcutFeedback {
            let fields = try Hades2PackWorkbench.fields(source, request: off)
            let report = Hades2PackWorkbench.object(fields["workbench"]).mapValues { $0.foundation }
            return WorkbenchState.ShortcutFeedback.confirm(report, controlID: "invincibility", expectedToggle: false)
        }
        XCTAssertEqual(try offFeedback(liveOff), .unconfirmed) // prior native ON
        liveOff["activeFeatures"] = .object(["invincibility": .bool(false)])
        XCTAssertEqual(try offFeedback(liveOff), .unconfirmed) // refusal with matching old OFF
        liveOff["preferenceApplyError"] = nil
        XCTAssertEqual(try offFeedback(liveOff), .disabled)
        liveOff["activeFeatures"] = .object([:])
        XCTAssertEqual(try offFeedback(liveOff), .unconfirmed) // no observation is not OFF
        liveOff["activeFeatures"] = .object(["invincibility": .bool(false)])
        liveOff["capabilities"] = .object([:])
        XCTAssertEqual(try offFeedback(liveOff), .deferred) // stored, but no setFeature dispatch
        liveOff["capabilities"] = .object(["setFeature": .bool(true)])
        liveOff["runtimeOutcomeUnknown"] = .bool(true)
        XCTAssertEqual(try offFeedback(liveOff), .unconfirmed)
        liveOff["runtimeOutcomeUnknown"] = nil
        liveOff["hasCurrentRuntimeObservations"] = .bool(false)
        XCTAssertEqual(try offFeedback(liveOff), .deferred)
        XCTAssertEqual(try offFeedback(state), .disabled) // detached intent
        var previous: BackendValue?
        var receipt: BackendFields = ["requestId":.string("modal"),"command":.string("open_sell_traits"),"outcome":.string("accepted")]
        XCTAssertNil(Hades2PackWorkbench.actionNotice(.object(receipt),previous:&previous,currentRequestID:"other"))
        XCTAssertNil(previous)
        XCTAssertEqual(Hades2PackWorkbench.actionNotice(.object(receipt),previous:&previous)?.text.key,"hades2.receipt.accepted")
        receipt["irrelevant"] = .integer(1)
        XCTAssertNil(Hades2PackWorkbench.actionNotice(.object(receipt),previous:&previous))
        receipt["outcome"] = .string("opened")
        XCTAssertEqual(Hades2PackWorkbench.actionNotice(.object(receipt),previous:&previous)?.text.key,"hades2.receipt.opened")
        XCTAssertNil(Hades2PackWorkbench.actionNotice(.object(receipt),previous:&previous))
        receipt["requestId"] = .string("another-modal")
        receipt["outcome"] = .string("accepted")
        XCTAssertEqual(Hades2PackWorkbench.actionNotice(.object(receipt),previous:&previous)?.tone,.information)
        receipt["outcome"] = .string("failed")
        let failed = Hades2PackWorkbench.actionNotice(.object(receipt),previous:&previous)
        XCTAssertEqual(failed?.text.key,"hades2.receipt.failed")
        XCTAssertEqual(failed?.tone,.warning)
        XCTAssertEqual(failed?.text.arguments,["hades2.spawn.purgingPool"])
        XCTAssertNil(Hades2PackWorkbench.actionNotice(.object(receipt),previous:&previous))
        let failedReport = try Hades2PackWorkbench.fields(state,notice:failed)
        XCTAssertEqual(Hades2PackWorkbench.object(Hades2PackWorkbench.object(failedReport["workbench"])["notice"])["tone"],.string("warning"))
        receipt["requestId"] = .string("gather")
        receipt["command"] = .string("generate_gathering")
        receipt["error"] = .string("hades2.gathering.unavailable.scene")
        XCTAssertEqual(Hades2PackWorkbench.actionNotice(.object(receipt),previous:&previous)?.text.key,"hades2.gathering.unavailable.scene")
        receipt["outcome"] = .string("outcome_unknown")
        let unknown = Hades2PackWorkbench.actionNotice(.object(receipt),previous:&previous)
        XCTAssertEqual(unknown?.text.key,"hades2.receipt.outcomeUnknown")
        XCTAssertEqual(unknown?.tone,.warning)
        XCTAssertNil(Hades2PackWorkbench.actionNotice(.object(receipt),previous:&previous))
        let sharedTitles = ["gameSpeed": "host.control.gameSpeed", "invincibility": "host.control.invincibility",
                            "infiniteMoney": "host.control.infiniteGold", "infiniteAmmo": "host.control.infiniteAmmo",
                            "damageMultiplier": "host.control.damageMultiplier", "moneyMultiplierEnabled": "host.control.goldGainMultiplier"]
        state["featureErrorPresentations"] = .object(Dictionary(uniqueKeysWithValues:
            (Array(sharedTitles.keys) + ["unknown"]).map { ($0, .object(["presentation": .string("hades2.error.runtimeActionFailed")])) }))
        let statTitles = ["moveSpeed": "host.control.movementSpeed", "attackSpeed": "host.control.attackSpeed",
                          "enemyHealth": "host.control.enemyHealthMultiplier", "enemyProjectileSpeed": "host.control.enemyProjectileSpeed"]
        state["desiredLocks"] = .object(["stats": .object(statTitles.mapValues { _ in .integer(150) })])
        let issues = try XCTUnwrap(Hades2PackWorkbench.project(state)?.currentIssues)
        for (id, title) in sharedTitles {
            XCTAssertEqual(issues.first { $0.id == "runtime." + id }?.title?.key, title)
        }
        XCTAssertNotNil(issues.first { $0.id == "runtime.unknown" })
        XCTAssertNil(issues.first { $0.id == "runtime.unknown" }?.title)
        for (id, title) in statTitles {
            XCTAssertEqual(issues.first { $0.id == "pendingLock.stat." + id }?.title?.key, title)
        }
    }
}
