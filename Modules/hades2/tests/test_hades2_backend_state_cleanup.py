MGT_PLATFORM = "macos"

import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tests"))
from swift_test_compiler import compile_swift_test

if sys.platform != "darwin":
    raise SystemExit("macOS-only Hades2 Swift state cleanup test")

ROOT = Path(__file__).resolve().parents[3]
SWIFTC = shutil.which("swiftc")
PYTHON = shutil.which("python3")
if not SWIFTC or not PYTHON:
    raise SystemExit("swiftc/python3 required")

harness = r'''
import AppKit
import Darwin
import Foundation
import Observation
import SwiftUI

func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

@MainActor
final class CollectionChanges {
    enum Field: Hashable, Sendable {
        case resources, traits, boons, elements
    }

    private(set) var changed: Set<Field> = []

    func track(_ field: Field, read: () -> Void) {
        withObservationTracking(read) { [weak self] in
            MainActor.assumeIsolated {
                _ = self?.changed.insert(field)
            }
        }
    }
}

@main
struct Main {
    static func main() {
        let session = TrainerBackendSession()
        let model = makeFixtureModel(Hades2GameModule.self, session: session,
            logSink: TrainerLogSink(url: URL(fileURLWithPath: "/dev/null"))) {
            Hades2TrainerModel(services: $0, shortcutDefaults: InMemoryDefaults())
        }

        // Pending targets stay visible without becoming live values. A stale
        // independent reply can acknowledge intent, never runtime observation.
        model.applyBackendPayload(["desiredLocks": ["stats": ["moveSpeed": 150], "rerolls": 13], "gameSpeed": 1.5])
        check(model.rerolls == nil && !model.rerollsLocked && model.moveSpeedValue == nil && !model.moveSpeedLocked,
              "pending durable locks appeared as live observations")
        check(model.desiredLocks.rerolls == 13 && model.desiredLocks.stats["moveSpeed"] == 150 &&
              model.gameSpeed == 1.5,
              "pending targets disappeared")
        check(model.hostCurrentIssues.contains { $0.id == "pendingLock.rerolls" && $0.text.arguments == ["13"] } &&
              model.hostCurrentIssues.contains { $0.id == "pendingLock.stat.moveSpeed" && $0.text.arguments == ["150%"] },
              "pending target values are absent from the existing current-issues presentation")
        model.applyBackendPayload(["connected": true, "rerolls": 13, "rerollsLocked": true,
            "stats": ["moveSpeed": ["value": 145, "target": 150, "locked": true]]])
        check(model.rerolls == 13 && model.moveSpeedValue == 145 && model.moveSpeedLocked &&
              !model.hostCurrentIssues.contains { $0.id.hasPrefix("pendingLock.") },
              "resident confirmation was replaced with its desired target")
        model.applyStaleBackendPayload(["desiredLocks": ["stats": ["moveSpeed": 160], "rerolls": 15],
            "rerolls": 99, "rerollsLocked": false, "stats": ["moveSpeed": ["value": 999, "locked": false]]])
        check(model.rerolls == 13 && model.rerollsLocked && model.moveSpeedValue == 145 && model.moveSpeedLocked &&
              model.desiredLocks.rerolls == 15 && model.desiredLocks.stats["moveSpeed"] == 160,
              "an independent desired acknowledgement polluted live observations")
        check(model.hostCurrentIssues.contains { $0.id == "pendingLock.rerolls" && $0.text.arguments == ["15"] },
              "the newly saved target was not presented as pending")
        model.backendDidStop()
        check(model.rerolls == nil && !model.rerollsLocked && model.moveSpeedValue == nil && !model.moveSpeedLocked &&
              model.desiredLocks.rerolls == 15 && model.desiredLocks.stats["moveSpeed"] == 160,
              "worker retirement retained live locks or discarded durable targets")
        model.applyBackendPayload(["desiredLocks": [:]])

        // A valid snapshot supplies browseable definitions, never detached values.
        do {
            let materials = makeFixtureModel(Hades2GameModule.self, session: TrainerBackendSession(),
                logSink: TrainerLogSink(url: URL(fileURLWithPath: "/dev/null"))) {
                Hades2TrainerModel(services: $0, shortcutDefaults: InMemoryDefaults())
            }
            func definitions() -> [MaterialResource.Definition] {
                materials.materialDisplay.definitions(connected: materials.connected, observed: materials.resources)
            }
            check(definitions().isEmpty, "cold Materials invented definitions")
            func material(_ id: String, _ en: String, _ zh: String, group: String, order: Int) -> [String: Any] {
                [
                    "id": id, "name": zh, "englishName": en, "count": 52, "locked": true,
                    "sectionKind": "resources", "sectionId": group,
                    "sectionTitle": "材料", "englishSectionTitle": "Materials",
                    "sortOrder": order,
                    "officialDescription": [
                        "en": ["text": en + " help.", "unavailableValues": false],
                        "zh-CN": ["text": zh + "说明。", "unavailableValues": false],
                    ],
                ]
            }
            let bones = material("MetaCurrency", "Bones", "骨骸", group: "fixture-primary", order: 0)
            let ashes = material("MetaCardPointsCommon", "Ashes", "灰烬", group: "fixture-other", order: 1)
            materials.applyBackendPayload(["connected": true, "pid": 41, "resources": [bones]])
            check(definitions().map(\.id) == ["MetaCurrency"],
                  "unversioned observation did not remain usable while live")
            materials.applyBackendPayload(["connected": true, "pid": 42, "version": "1.143476"])
            check(materials.resources.isEmpty && definitions().isEmpty,
                  "the first identified build inherited an unversioned prior process")
            materials.applyBackendPayload([
                "connected": true, "pid": 42, "version": "1.143476", "resources": [bones, ashes],
                "capabilities": ["setResource": true],
            ])
            check(materials.resources.map(\.count) == [52, 52]
                    && definitions().map(\.id) == ["MetaCurrency", "MetaCardPointsCommon"],
                  "live observations or material definitions were lost")
            materials.applyBackendPayload([
                "connected": false, "version": "", "hasCurrentRuntimeObservations": false, "resources": [],
            ])
            materials.applyStaleBackendPayload([
                "connected": true, "resources": [material("OldResource", "Old", "旧", group: "retired", order: 2)],
            ])
            check(materials.resources.isEmpty && !materials.canUseMaterialEditor
                    && definitions().map(\.id) == ["MetaCurrency", "MetaCardPointsCommon"],
                  "detach kept live data or accepted a stale worker definition")

            _ = NSApplication.shared.setActivationPolicy(.prohibited)
            let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
            localization.registerModulePresentation(prefix: Hades2GameModule.presentationKeyPrefix,
                                                    resolver: Hades2GameModule.presentationText)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 1000),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: Hades2ResourcesSection(model: materials)
                .frame(width: 760).trainerTheme(.standard).environmentObject(localization))
            window.contentView = host
            defer { window.close() }
            func materialPopup(_ view: NSView) -> NSPopUpButton? {
                if let popup = view as? NSPopUpButton,
                   popup.accessibilityLabel() == localization.string("hades2.resource.materials") { return popup }
                return view.subviews.lazy.compactMap(materialPopup).first
            }
            for (language, first, second, heading, help) in [
                (TrainerPresentationLanguage.en, "Bones", "Ashes", "Materials", "Bones help."),
                (.zhCN, "骨骸", "灰烬", "材料", "骨骸说明。"),
            ] {
                localization.language = language
                host.layoutSubtreeIfNeeded()
                RunLoop.current.run(until: Date().addingTimeInterval(0.10))
                guard let popup = materialPopup(host), popup.isEnabled else {
                    check(false, "loaded-but-detached material popup is not browseable")
                    return
                }
                let rows = popup.itemArray
                check(rows.filter { $0.title == heading }.count == 2,
                      "distinct native groups with equal labels collapsed")
                check(rows.filter { $0.representedObject is String }.map(\.title) == [first, second]
                      && rows.first { $0.title == first }?.accessibilityHelp() == help,
                      "detached choices lost exact localized help or exposed old counts and locks")
            }

            let unknown = material("UnknownBuildResource", "Unknown", "未知", group: "unbound", order: 0)
            materials.applyBackendPayload(["connected": true, "pid": 43, "resources": [unknown]])
            check(definitions().map(\.id) == ["UnknownBuildResource"],
                  "the unversioned replacement did not present its own live observation")
            materials.applyBackendPayload(["connected": false, "version": ""])
            check(definitions().map(\.id) == ["MetaCurrency", "MetaCardPointsCommon"],
                  "unversioned replacement contaminated the last verified build's cache")
            materials.applyBackendPayload(["connected": true, "pid": 44, "version": "1.143476"])
            check(materials.resources.isEmpty && definitions().count == 2,
                  "same build replacement applied stale material observations")
            materials.applyBackendPayload(["connected": true, "pid": 44, "resources": [ashes]])
            check(materials.resources.map(\.id) == ["MetaCardPointsCommon"]
                  && definitions().map(\.id) == ["MetaCardPointsCommon"],
                  "new snapshot did not supersede the prior definition list")
            materials.applyBackendPayload(["connected": false, "version": "1.200000",
                                           "hasCurrentRuntimeObservations": false])
            check(materials.resources.isEmpty && definitions().isEmpty,
                  "old build definitions survived an observed build change")
        }

        // Resident status uses explicit null to retire a value, even when
        // the process and transport stay live. Real zero remains readable.
        let metricModel = makeFixtureModel(Hades2GameModule.self, session: TrainerBackendSession(),
            logSink: TrainerLogSink(url: URL(fileURLWithPath: "/dev/null"))) {
            Hades2TrainerModel(services: $0, shortcutDefaults: InMemoryDefaults())
        }
        metricModel.applyBackendPayload([
            "connected": true, "pid": 4242, "health": 77, "maxHealth": 90,
            "mana": 12, "maxMana": 50, "armor": 2, "spellCharge": 5, "spellChargeCost": 20,
            "rerolls": 3, "money": 24, "desiredLocks": ["vitals": ["health": ["current": 35, "max": 90]]],
        ])
        metricModel.applyBackendPayload(["connected": true, "pid": 4242])
        check(metricModel.health == 77 && metricModel.spellCharge == 5,
              "omitted metrics erased existing observations")
        metricModel.applyBackendPayload([
            "connected": true, "pid": 4242, "health": NSNull(), "maxHealth": NSNull(),
            "mana": NSNull(), "maxMana": NSNull(), "armor": NSNull(),
            "spellCharge": NSNull(), "spellChargeCost": NSNull(),
        ])
        check(metricModel.health == nil && metricModel.maxHealth == nil && metricModel.mana == nil &&
              metricModel.maxMana == nil && metricModel.armor == nil && metricModel.spellCharge == nil &&
              metricModel.spellChargeCost == nil && metricModel.rerolls == 3 && metricModel.money == 24 &&
              metricModel.desiredLocks.vitals["health"]?["current"] == 35,
              "owner retirement retained unavailable values or lost independent observations/intent")
        metricModel.applyStaleBackendPayload(["health": 77])
        check(metricModel.health == nil, "foreign observation restored retired health")
        metricModel.applyBackendPayload([
            "connected": true, "pid": 4242, "health": 0, "mana": 0, "armor": 0,
            "spellCharge": 0, "rerolls": 0, "money": 0, "capabilities": ["setHealth": false],
        ])
        check(metricModel.health == 0 && metricModel.mana == 0 && metricModel.armor == 0 &&
              metricModel.spellCharge == 0 && metricModel.rerolls == 0 && metricModel.money == 0 &&
              !metricModel.canEditVital("health", field: "current"),
              "native zero disappeared or display evidence granted edit authority")

        // A lost reply may echo the pre-action snapshot (including counts and
        // lock flags). Keep the connection, receipt and saved intent, not the echo.
        let baseline: [String: Any] = [
            "connected": true, "pid": 4242, "status": "ready", "health": 75, "healthLocked": true,
            "desiredFeatures": ["invincibility": true], "activeFeatures": ["invincibility": true],
            "desiredLocks": ["rerolls": 13], "rerolls": 13, "rerollsLocked": true,
            "resources": [["id": "MetaCurrency", "name": "骨骸", "englishName": "Bones", "count": 17]],
            "biomeTime": 22, "spellCharge": 3, "stats": ["dodge": ["value": 19, "locked": true]],
        ]
        metricModel.applyBackendPayload(baseline)
        check(metricModel.resources.first?.count == 17 && metricModel.healthLocked && metricModel.dodgeLocked,
              "fixture did not publish live values")
        var lost = baseline
        lost["status"] = "restart_required"
        lost["recovery"] = ["outcome": "unknown", "method": "set_resource", "pid": 4242] as [String: Any]
        for reply in [lost, ["resources": baseline["resources"]!, "health": 75]] {
            metricModel.applyBackendPayload(reply)
            check(metricModel.connected && metricModel.pid == 4242 && metricModel.status == "restart_required"
                  && metricModel.recoveryText?.key == "hades2.error.restartRequired"
                  && metricModel.invincibility && metricModel.desiredLocks.rerolls == 13,
                  "unknown reply disconnected the owner or discarded recovery or intent")
            check(metricModel.health == nil && !metricModel.healthLocked && metricModel.resources.isEmpty
                  && metricModel.rerolls == nil && !metricModel.rerollsLocked && metricModel.biomeTime == nil
                  && metricModel.spellCharge == nil && !metricModel.dodgeLocked && metricModel.dodgeValue == nil
                  && metricModel.activeFeatures.isEmpty,
                  "unknown reply presented pre-action observations as current")
        }

        // A confirmed result with a lost acknowledgement is not an unknown action.
        var confirmed = baseline
        confirmed["connected"] = false
        confirmed["status"] = "restart_required"
        confirmed["recovery"] = ["outcome": "confirmed", "method": "lock_vital", "pid": 4242] as [String: Any]
        metricModel.applyBackendPayload(confirmed)
        check(metricModel.health == 75 && metricModel.healthLocked
              && metricModel.recoveryText?.key == "hades2.recovery.confirmed",
              "confirmed result lost the decoded lock or receipt")
        var waiting = baseline
        waiting["status"] = "waiting"
        waiting["hasCurrentRuntimeObservations"] = false
        waiting["recovery"] = NSNull()
        for enabled in [true, false] {
            waiting["desiredFeatures"] = ["invincibility": enabled]
            metricModel.applyBackendPayload(waiting)
            check(metricModel.connected && metricModel.status == "waiting" && metricModel.invincibility == enabled
                  && metricModel.health == nil && metricModel.activeFeatures.isEmpty && metricModel.resources.isEmpty,
                  "waiting profile or reset revived withdrawn observations")
        }
        metricModel.applyBackendPayload(baseline)
        check(metricModel.health == 75 && metricModel.resources.first?.count == 17,
              "new observations did not resume after recovery")

        // Pending resources resolve the catalog name in the current language.
        // An unloaded catalog retains the resource's identity.
        model.applyBackendPayload([
            "desiredLocks": ["resources": ["MetaCurrency": 50, "UnloadedResource": 7]],
            "resources": [["id": "MetaCurrency", "name": "原生材料", "englishName": "Native Material", "count": 2]],
        ])
        let resourceTitle = model.hostCurrentIssues.first { $0.id == "pendingLock.resource.MetaCurrency" }!.title!
        check(Hades2Presentation.shared.text(resourceTitle, language: .zhCN) == "原生材料"
                && Hades2Presentation.shared.text(resourceTitle, language: .en) == "Native Material",
              "pending resource did not use the active language")
        check(model.hostCurrentIssues.first { $0.id == "pendingLock.resource.UnloadedResource" }?.title?.arguments == ["UnloadedResource"],
              "an unloaded resource lost its pending identity")
        model.applyBackendPayload(["desiredLocks": [:], "resources": []])

        let warningKey = "hades2.error.missingOfficialNames"
        func warningArguments() -> [String]? {
            model.hostCurrentIssues.first { $0.text.key == warningKey }?.text.arguments
        }
        model.applyBackendPayload([
            "warnings": [warningKey],
            "warningArguments": [warningKey: ["Hades II", "3"]],
        ])
        check(warningArguments() == ["Hades II", "3"], "missing warning arguments")
        model.applyBackendPayload(["warningArguments": [warningKey: ["Hades II", "4"]]])
        check(warningArguments() == ["Hades II", "4"], "argument-only patch was lost")
        model.applyBackendPayload(["warnings": ["hades2.warning.dataMigrationFailed", warningKey]])
        check(warningArguments() == ["Hades II", "4"], "warning-only patch erased arguments")
        model.applyBackendPayload(["warningArguments": NSNull()])
        check(warningArguments() == [], "explicit argument removal retained stale values")
        model.applyBackendPayload(["warnings": []])

        // Full snapshots invalidate changed collections. Repeating the same
        // snapshot or applying a scalar patch leaves those observers alone.
        func changedCollections(_ payload: [String: Any]) -> Set<CollectionChanges.Field> {
            let changes = CollectionChanges()
            changes.track(.resources) { _ = model.resources }
            changes.track(.traits) { _ = model.currentRunTraits }
            changes.track(.boons) { _ = model.boons }
            changes.track(.elements) { _ = model.elements }
            model.applyBackendPayload(payload)
            return changes.changed
        }
        // A full resident snapshot belongs to a connected runtime. Detached
        // catalog metadata is not stored in the live collection.
        model.applyBackendPayload(["connected": true, "pid": 9701])
        let fullSnapshot: [String: Any] = [
            "resources": [["id": "MetaCurrency", "name": "Synthetic Resource", "count": 41]],
            "currentRunTraits": [[
                "generationId": "generation", "runId": "run", "instanceId": "observed-1", "name": "Test Trait",
            ]],
            "boons": [["id": "TestBoon", "name": "Test Boon"]],
            "elements": [["id": "Fire", "name": "Fire", "count": 1]],
        ]
        check(changedCollections(fullSnapshot) == [.resources, .traits, .boons, .elements],
              "full snapshot omitted a changed collection")
        check(changedCollections(fullSnapshot).isEmpty, "identical snapshot invalidated a collection")
        check(changedCollections(["health": 88.0]).isEmpty && model.health == 88,
              "scalar mutation patch invalidated an unrelated collection")
        check(changedCollections(["resources": [
            ["id": "MetaCurrency", "name": "Synthetic Resource", "count": 42],
        ]]) == [.resources], "resource patch invalidated an unrelated collection")

        model.applyBackendPayload(["elements": [
            ["id": "Fire", "name": "Fire", "count": 4, "locked": true],
            ["id": "Water", "name": "Water", "count": 8, "locked": false],
            ["id": "Fire", "name": "Duplicate Fire", "count": 99, "locked": false],
        ]])
        check(model.elements.map(\.id) == ElementCount.ids &&
                model.elements[0].count == 4 && model.elements[0].locked,
              "duplicate element identities escaped observation decoding")
        func observedElementCounts() -> [String: Double] {
            Dictionary(uniqueKeysWithValues: model.elements.compactMap { element in
                element.count.map { (element.id, $0) }
            })
        }
        let elementCounts = observedElementCounts()
        check(elementCounts == ["Fire": 4, "Water": 8], "unique element observations lost their values")
        model.applyBackendPayload(["health": 91.0])
        check(observedElementCounts() == elementCounts, "scalar patch erased element observations")
        model.applyBackendPayload(["elements": []])
        check(model.elements.map(\.id) == ElementCount.ids && model.elements.allSatisfy { $0.count == nil && !$0.locked },
              "empty element snapshot retained stale observations")

        // An old name-level capability cannot authorize the selected-instance
        // action. The current capability preserves the exact row identity.
        var selectedTrait: [String: Any] = [
            "generationId": "generation", "runId": "run", "instanceId": "selected-502",
            "name": "OrdinaryDuplicate", "removalCapability": "nameLevelAllMatching",
        ]
        model.applyBackendPayload(["currentRunTraits": [selectedTrait]])
        check(model.currentRunTraits.count == 1 && !model.currentRunTraits[0].canRemove,
              "legacy all-matching capability authorized selected-instance removal")
        selectedTrait["removalCapability"] = "singleInstanceForce"
        model.applyBackendPayload(["currentRunTraits": [selectedTrait]])
        check(model.currentRunTraits[0].canRemove && model.currentRunTraits[0].instanceID == "selected-502",
              "single-instance capability lost selected identity")

        let setOccurrence = Hades2Request.applyWorldOccurrence(target: "npc:Nemesis")
        check(setOccurrence.command == .applyWorldOccurrence,
              "occurrence request routed to the wrong Host command")
        check(setOccurrence.params["target"] as? String == "npc:Nemesis",
              "occurrence target identity was not serialized opaquely")
        let clearOccurrence = Hades2Request.cancelWorldOccurrence(leaseToken: "occurrence-lease-1")
        check(clearOccurrence.command == .cancelWorldOccurrence,
              "occurrence cancellation routed to the wrong Host command")
        check(clearOccurrence.params["leaseToken"] as? String == "occurrence-lease-1",
              "clearing occurrence did not serialize its lease token")

        // U-03: a sparse payload cannot clear a warning. Explicit null or an
        // empty warnings array clears it; nonempty values replace it.
        model.warning = "stale warning"
        model.applyBackendPayload([:])
        check(model.warning == "stale warning", "absent warning cleared the prior value")
        model.applyBackendPayload(["warning": NSNull()])
        check(model.warning.isEmpty, "null warning did not clear the prior value")
        model.applyBackendPayload(["warnings": ["current warning"]])
        check(model.warning == "current warning", "present warnings array was not displayed")
        model.applyBackendPayload(["status": "ready"])
        check(model.warning == "current warning", "unrelated status erased the warning")
        model.applyBackendPayload(["warnings": [String]()])
        check(model.warning.isEmpty, "empty warnings array did not clear the prior value")
        model.applyBackendPayload(["warning": "current warning"])
        check(model.warning == "current warning", "present warning string was not displayed")
        model.applyBackendPayload(["warnings": NSNull(), "warning": "stale legacy warning"])
        check(model.warning.isEmpty, "null warnings did not clear or defer to legacy warning")
        model.applyBackendPayload(["warnings": ["array wins"], "warning": "legacy value"])
        check(model.warning == "array wins", "warnings array did not take precedence")

        // Durable recovery survives backend replacement and sparse replies.
        // A decoded receipt followed by connection loss must remain distinct
        // from an action whose outcome is unknown.
        let unknownRecovery: [String: Any] = ["outcome": "unknown", "method": "spawn_reward", "pid": 42]
        let confirmedRecovery: [String: Any] = ["outcome": "confirmed", "method": "spawn_reward", "pid": 42]
        func recoveryIssueKey() -> String? {
            model.hostCurrentIssues.first { $0.id == "recovery" }?.text.key
        }
        model.applyBackendPayload([
            "connected": false, "pid": 42, "status": "restart_required", "recovery": unknownRecovery,
        ])
        check(recoveryIssueKey() == "hades2.error.restartRequired",
              "unknown recovered action lost the no-repeat and game-restart explanation")
        model.applyBackendPayload(["profiles": []])
        check(recoveryIssueKey() == "hades2.error.restartRequired",
              "sparse management payload cleared durable recovery")
        model.applyBackendPayload(["recovery": confirmedRecovery])
        check(recoveryIssueKey() == "hades2.recovery.confirmed",
              "confirmed action followed by connection loss was presented as unknown")
        model.applyStaleBackendPayload(["pid": 41, "recovery": unknownRecovery])
        check(recoveryIssueKey() == "hades2.recovery.confirmed",
              "stale process recovery replaced the current lifetime's receipt")
        model.applyBackendPayload([
            "recovery": ["outcome": "unknown", "method": "spawn_reward", "pid": 41],
        ])
        check(recoveryIssueKey() == "hades2.recovery.confirmed",
              "recovery for a different PID replaced current lifetime evidence")
        model.backendDidStop()
        check(recoveryIssueKey() == "hades2.recovery.confirmed",
              "backend stop erased recovery for the surviving game process")
        model.applyBackendPayload(["connected": false, "pid": 42, "status": "restart_required"])
        check(recoveryIssueKey() == "hades2.recovery.confirmed",
              "sparse backend startup lost confirmed recovery")
        model.applyBackendPayload(["status": "ready", "recovery": NSNull()])
        check(recoveryIssueKey() == nil, "explicit recovery completion retained the old warning")
        model.applyBackendPayload(["recovery": unknownRecovery])
        model.applyBackendPayload(["pid": 43, "status": "disconnected"])
        check(recoveryIssueKey() == nil, "new process retained the prior lifetime's recovery")
        model.applyBackendPayload(["recovery": ["outcome": "unavailable"]])
        check(recoveryIssueKey() == "hades2.error.recoveryFailed",
              "unavailable durable recovery had no storage recovery explanation")
        model.applyBackendPayload(["recovery": NSNull()])
        check(recoveryIssueKey() == nil, "explicit null did not clear unavailable recovery")
        model.applyBackendPayload([
            "recovery": ["outcome": "unknown", "method": "spawn_reward", "pid": 43],
        ])
        model.hostTargetLifetimeChanged(observation: .init(
            isRunning: true, launchGeneration: 1, processIdentifier: 43
        ))
        check(recoveryIssueKey() == nil, "same-PID game restart retained old recovery presentation")
        model.applyBackendPayload([
            "connected": false, "pid": NSNull(), "status": "restart_required",
            "recovery": ["outcome": "unknown", "method": "spawn_reward", "pid": 43],
        ])
        model.hostTargetLifetimeChanged(observation: .init(
            isRunning: true, launchGeneration: 2, processIdentifier: 44
        ))
        check(recoveryIssueKey() == nil,
              "PID-less recovered state left a restart warning on the new game lifetime")

        // Resident full snapshots explicitly clear nullable run observations;
        // sparse Profile/Save patches still preserve them and the catalogs.
        let sampleWorldActions: [String: Any] = [
            "exits": [[
                "doorToken": "exit-1",
                "objectId": 101,
                "ordinal": 1,
                "roomName": "RoomOpening",
                "reward": "RoomMoneyDrop",
                "targets": [
                    ["kind": "reward", "id": "RoomMoneyDrop"],
                    ["kind": "roomCategory", "id": "current", "acceptsReward": true],
                ],
                "activeLease": [
                    "room": "current",
                    "reward": "RoomMoneyDrop",
                    "leaseToken": "exit-lease-1",
                ],
            ]],
            "occurrence": [
                "target": "npc:Nemesis",
                "leaseToken": "occurrence-lease-1",
            ],
        ]
        model.applyBackendPayload([
            "spellChargeCost": 20.0,
            "worldActions": sampleWorldActions,
            "occurrenceTargets": [
                ["id": "npc:Nemesis", "kind": "character", "sourceId": "Nemesis"],
                ["id": "shop:Charon", "kind": "shop", "sourceId": "Charon"],
            ],
        ])
        check(model.worldActionExits.count == 1,
              "partial resident observation was rejected before the Profile update")
        model.applyBackendPayload(["profiles": []])
        check(
            model.spellChargeCost == 20
                && model.worldActionExits.count == 1
                && model.worldActionExits[0].activeLease?.reward == "RoomMoneyDrop"
                && model.activeWorldOccurrenceTarget == "npc:Nemesis"
                && model.occurrenceTargets.map(\.id) == ["npc:Nemesis", "shop:Charon"],
            "sparse Profile payload erased run or world-action state"
        )
        model.applyBackendPayload([
            "spellChargeCost": NSNull(),
            "worldActions": ["exits": [[String: Any]]()],
        ])
        check(
            model.spellChargeCost == nil
                && model.worldActionExits.isEmpty
                && model.worldOccurrence == nil
                && model.activeWorldOccurrenceTarget == nil,
            "full resident snapshot did not clear absent Hex/world-action state"
        )

        // A Core-owned feature failure keeps its Host presentation identity and
        // arguments across the untyped backend payload. Legacy runtime-owned
        // featureErrors remain usable beside it rather than forcing either
        // owner into the other's localization table.
        model.applyBackendPayload([
            "featureErrors": ["invincibility": "native runtime refusal"],
            "featureErrorPresentations": [
                "gameSpeed": [
                    "presentation": "host.timeWarp.error.setFailed",
                    "arguments": [-7],
                ],
            ],
        ])
        check(model.runtimeIssuePresentations.count == 2,
              "runtime issue owners were not merged")
        let speedIssue = model.runtimeIssuePresentations.first { $0.featureID == "gameSpeed" }
        check(speedIssue?.token.key == "host.timeWarp.error.setFailed",
              "Host feature presentation key was flattened or lost")
        check(speedIssue?.token.arguments == ["-7"],
              "Host feature presentation arguments were lost")
        model.applyBackendPayload(["status": "ready"])
        check(model.runtimeIssuePresentations.count == 2,
              "sparse state update erased runtime issue presentations")

        // Seed both runtime observations and durable desired intent.
        model.invincibility = true
        model.applyBackendPayload(["gameSpeed": 2.5])
        model.damageMultiplier = 3.0
        model.moneyMultiplier = 4.0
        model.resourceMultiplier = 5.0
        model.boonRarityTarget = "Epic"
        model.boonForceLegendary = true
        model.boonForceDuo = true
        model.moneyMultiplierEnabled = true
        model.resourceMultiplierEnabled = true
        model.applyBackendPayload(["worldActions": sampleWorldActions])

        model.connected = true
        model.pid = 123
        model.version = "1.139672"
        model.scene = "run"
        model.capabilities = ["setHealth": true, "setMana": true, "setArmor": true]
        model.activeFeatures = ["invincibility": true]
        model.dormantFeatures = ["infiniteMana": true]
        model.featureSupport = ["invincibility": true]
        model.statSupport = ["grasp": true]
        model.statAvailable = ["grasp": true]
        model.health = 99
        model.maxHealth = 120
        model.healthLocked = true
        model.mana = 44
        model.maxMana = 60
        model.manaLocked = false
        model.armor = 7
        model.armorLocked = true
        model.spellCharge = 12
        model.spellChargeCost = 20
        model.money = 321
        model.moneyLocked = true
        model.rerolls = 4
        model.rerollsLocked = true
        model.runCount = 9
        model.graspValue = 30
        model.graspLocked = true
        model.dodgeValue = 12.5
        model.dodgeLocked = false
        model.critValue = 13
        model.chargeSpeedValue = 14
        model.moveSpeedValue = 15
        model.sprintSpeedValue = 16
        model.dashSpeedValue = 17
        model.attackSpeedValue = 18
        model.manaRegenValue = 19
        model.enemyDamageValue = 20
        model.enemyHealthValue = 21
        model.applyBackendPayload(["elements": [["id": "Fire", "name": "火", "count": 8, "locked": true]]])
        model.resources = [MaterialResource(
            definition: .init(id: "Bones", name: "骨头", englishName: "Bones", sectionID: "resources",
                              sectionTitle: "资源", englishSectionTitle: "Resources", sortOrder: 0,
                              officialDescription: [:]),
            count: 10, locked: true
        )]
        model.boons = [BoonOption(
            id: "boon", name: "祝福", englishName: "Boon", category: "祝福", englishCategory: "Boon",
            kind: "loot", group: "pickup", targetID: "boon", officialName: true,
            sectionTitle: "", englishSectionTitle: "", sourceId: "",
            sourceName: "", sourceEnglishName: "", nativeChoice: false, nativeChoiceTitle: "",
            nativeChoiceEnglishTitle: "", acquisitionMode: "", rarities: [], supportsLevel: false,
            sortSection: 0, sortGroup: 0, sortOrder: 0
        )]
        model.diagnostics = [TrainerDiagnosticCheck(name: "check", ok: false, detail: "detail")]
        model.warning = "runtime warning"
        model.runtimeIssue = "runtime issue"

        let receipt: [String: Any] = [
            "requestId": "request-1",
            "command": "open_special_choice",
            "outcome": "accepted",
        ]
        // A failed receipt is the case that must not mask a later message.
        let failedReceipt: [String: Any] = [
            "requestId": "request-2",
            "command": "open_special_choice",
            "outcome": "failed",
            "error": "synthetic failure",
        ]
        model.applyBackendPayload(["lastAction": receipt])
        check(!model.noticeText.key.isEmpty, "action receipt was not presented before reset")
        check(model.noticeText.key == "hades2.receipt.accepted", "receipt did not present the accepted copy")

        model.backendDidStop()

        // U-04: backend termination must discard only observed/session state.
        check(!model.connected && model.pid == nil, "connection identity survived termination")
        // An undetected version is the empty language-neutral state; the
        // connection detail resolves it to the awaiting-detection key.
        check(model.version.isEmpty, "runtime version survived termination")
        check(model.connectionDetailText.key == "hades2.status.awaitingDetect",
              "awaiting-detection state was not restored")
        check(model.scene == "unknown", "scene survived termination")
        check(model.capabilities.isEmpty && model.activeFeatures.isEmpty && model.dormantFeatures.isEmpty,
              "runtime feature state survived termination")
        check(model.featureSupport.isEmpty && model.statSupport.isEmpty && model.statAvailable.isEmpty,
              "runtime support state survived termination")
        check(model.health == nil && model.maxHealth == nil && !model.healthLocked,
              "locked health observation survived termination")
        check(model.mana == nil && model.maxMana == nil && !model.manaLocked,
              "unlocked mana observation survived termination")
        check(model.armor == nil && !model.armorLocked,
              "locked armor observation survived termination")
        check(model.spellCharge == nil && model.spellChargeCost == nil,
              "spell charge state survived termination")
        check(model.money == nil && !model.moneyLocked && model.rerolls == nil && !model.rerollsLocked,
              "locked resource observations survived termination")
        check(model.graspValue == nil && !model.graspLocked && model.dodgeValue == nil && !model.dodgeLocked,
              "stat observations survived termination")
        check(model.critValue == nil && model.chargeSpeedValue == nil && model.moveSpeedValue == nil
                && model.sprintSpeedValue == nil && model.dashSpeedValue == nil
                && model.attackSpeedValue == nil && model.manaRegenValue == nil
                && model.enemyDamageValue == nil && model.enemyHealthValue == nil,
              "unlocked stat observations survived termination")
        check(model.runCount == nil, "run count survived termination")
        check(model.elements.map(\.id) == ElementCount.ids && model.elements.allSatisfy { $0.count == nil && !$0.locked }
                && model.resources.isEmpty && model.boons.isEmpty,
              "runtime collections survived termination")
        check(model.diagnostics.isEmpty,
              "diagnostics survived termination")
        check(model.warning.isEmpty && model.runtimeIssue.isEmpty,
              "runtime messages survived termination")
        check(model.noticeText.key.isEmpty && model.errorText.key.isEmpty
                && model.runtimeIssuePresentations.isEmpty,
              "presentation tokens survived termination")
        check(
            model.worldActionExits.isEmpty
                && model.worldOccurrence == nil
                && model.activeWorldOccurrenceTarget == nil
                && model.selectedWorldExitToken.isEmpty
                && model.selectedWorldExitTarget.isEmpty,
            "live world actions survived backend termination"
        )

        // A Hades-owned token must not outlive a newer Core-owned message.
        // The banner prefers the Hades token, so a stale receipt error would
        // otherwise mask a real Core failure -- and a real success notice.
        model.applyBackendPayload(["lastAction": failedReceipt])
        check(!model.errorText.key.isEmpty, "a failed receipt did not present an error")
        model.error = "host.backend.error.operationFailed"
        check(model.errorText.key.isEmpty,
              "a stale Hades error token masked a newer Core-owned error")
        model.notice = "host.backend.notice.completed"
        check(model.errorText.key.isEmpty && model.noticeText.key.isEmpty,
              "a failed receipt masked a later success notice")
        model.clearPresentedNoticeForTest()
        model.clearPresentedErrorForTest()

        // A failed non-idempotent action must never present as success. The
        // removal path is a runtime mutation wrapped in pcall, so it reports
        // failure through the receipt rather than by raising; if the model
        // missed remove_trait, the player saw a green success while the trait
        // was still owned. Asserted on presented state, not on source text.
        model.clearPresentedNoticeForTest()
        model.clearPresentedErrorForTest()
        model.applyBackendPayload(["lastAction": [
            "requestId": "request-3",
            "command": "remove_trait",
            "outcome": "failed",
            "error": "Trait is not sell-eligible, so no safe removal exists: BoonOfHermes",
        ]])
        check(model.noticeText.key.isEmpty,
              "a failed trait removal presented a success notice")
        check(!model.errorText.key.isEmpty,
              "a failed trait removal presented no error")
        check(model.errorText.key.hasPrefix("hades2."),
              "a failed trait removal did not present Hades-owned copy")

        // The receipt must be forgotten so an identical receipt from a new
        // backend lifetime is presented rather than deduplicated as stale.
        model.applyBackendPayload(["lastAction": receipt])
        check(!model.noticeText.key.isEmpty, "last action receipt was not presented after termination")
        // Deduplication is keyed on receipt identity, not on the presented copy,
        // so the same receipt is suppressed until the copy is cleared.
        model.clearPresentedNoticeForTest()
        model.applyBackendPayload(["lastAction": receipt])
        check(model.noticeText.key.isEmpty, "identical receipt was not deduplicated within one backend lifetime")
        model.backendDidStop()
        model.clearPresentedNoticeForTest()
        model.applyBackendPayload(["lastAction": receipt])
        check(!model.noticeText.key.isEmpty, "last action receipt deduplication survived backend termination")

        // Durable desired intent remains available for replay.
        check(model.invincibility && model.gameSpeed == 2.5 && model.damageMultiplier == 3.0,
              "durable feature intent was cleared")
        check(model.moneyMultiplier == 4.0 && model.resourceMultiplier == 5.0,
              "durable multiplier intent was cleared")
        check(model.boonRarityTarget == "Epic",
              "durable boon rarity intent was cleared")
        check(
            model.boonForceLegendary && model.boonForceDuo,
            "durable boon force intent was cleared"
        )
        check(model.moneyMultiplierEnabled && model.resourceMultiplierEnabled,
              "durable multiplier toggles were cleared")

        // Unreadable or corrupt shortcut layout versions keep Hades2TrainerModel read-only.
        for corruptValue: Any in ["invalid", Double(0.0)] {
            let corruptDefaults = InMemoryDefaults()
            corruptDefaults.set(corruptValue, forKey: "hades2.shortcut.layoutVersion")
            let protectedModel = makeFixtureModel(
                Hades2GameModule.self,
                session: TrainerBackendSession(),
                logSink: TrainerLogSink(url: URL(fileURLWithPath: "/dev/null"))
            ) {
                Hades2TrainerModel(services: $0, shortcutDefaults: corruptDefaults)
            }
            check(protectedModel.shortcutEditingUnavailableKey == "host.hotkeys.layoutUnavailable",
                  "corrupt layout did not surface unavailable shortcut key for \(corruptValue)")
            let attemptedChord = HotkeyChord(keyCode: 18, modifiers: HotkeyChord.commandModifier, keyLabel: "1")
            check(protectedModel.setShortcut(action: .invincibility, chord: attemptedChord)
                  == .rejected(messageKey: "host.hotkeys.layoutUnavailable"),
                  "setShortcut accepted an edit while shortcut layout was unreadable")
            protectedModel.resetShortcuts()
            protectedModel.applyBackendPayload([
                "shortcuts": [
                    "_layoutVersion": 1,
                    "invincibility": attemptedChord.payload,
                ]
            ])
            check(protectedModel.profileShortcutWarning?.key == "host.hotkeys.layoutUnavailable",
                  "profile shortcut import did not report unavailable storage warning")
            check(corruptDefaults.object(forKey: "hades2.shortcut.action.invincibility") == nil,
                  "protected defaults recorded a shortcut write while read-only")
        }

        // Catalog publication must match the latest live generation even
        // when the PID stays the same. Sparse status preserves browse data.
        model.applyBackendPayload(["connected": true, "pid": 9701, "catalogGeneration": "one", "health": 57])
        model.applyBackendPayload(["pid": 9701, "catalogGeneration": "one",
            "boons": [["id": "OriginalCatalog", "name": "Original"]]])
        check(model.connected && model.boons.map(\.id) == ["OriginalCatalog"],
              "separate catalog did not update after connection")
        model.applyBackendPayload(["connected": true, "pid": 9701, "health": 51])
        check(model.boons.map(\.id) == ["OriginalCatalog"],
              "sparse same-generation status cleared the live catalog")
        model.applyBackendPayload(["connected": true, "pid": 9701, "catalogGeneration": "two", "health": 43])
        model.applyBackendPayload(["pid": 9701, "catalogGeneration": "one",
            "boons": [["id": "LateCatalog", "name": "Late"]]])
        check(model.connected && model.boons.isEmpty && model.browsableBoons.map(\.id) == ["OriginalCatalog"],
              "generation change lost static browse data or let the old snapshot remain actionable")
        model.applyBackendPayload(["pid": 9701, "catalogGeneration": "two",
            "boons": [["id": "NewCatalog", "name": "New"]]])
        check(model.connected && model.boons.map(\.id) == ["NewCatalog"] && model.health == 43,
              "catalog publication changed live state or ignored the current generation")

        // The worker distinguishes these bytes, even though Swift displays
        // the strings identically. Old definitions may be browsed, never used.
        let oldSlot = "slot-\u{e9}", newSlot = "slot-e\u{301}"
        model.applyBackendPayload(["connected": true, "pid": 9701, "catalogGeneration": oldSlot])
        model.applyBackendPayload(["pid": 9701, "catalogGeneration": oldSlot,
            "boons": [["id": "PreviousSlot", "name": "Previous"]]])
        model.applyBackendPayload(["connected": true, "pid": 9701, "catalogGeneration": newSlot])
        check(model.boons.isEmpty && model.browsableBoons.map(\.id) == ["PreviousSlot"],
              "canonically equivalent slot retained actionable rows")
        model.applyBackendPayload(["pid": 9701, "catalogGeneration": oldSlot,
            "boons": [["id": "LateSlot", "name": "Late"]]])
        check(model.boons.isEmpty, "a late catalog crossed an opaque generation boundary")
        model.applyBackendPayload(["pid": 9701, "catalogGeneration": newSlot,
            "boons": [["id": "CurrentSlot", "name": "Current"]]])
        check(model.boons.map(\.id) == ["CurrentSlot"], "current slot catalog was discarded")

        print("hades2_backend_state_cleanup_ok")
    }
}
'''

with tempfile.TemporaryDirectory(prefix="mgt-hades-state-cleanup-") as td:
    td = Path(td)
    main_path = td / "main.swift"
    binary = td / "state_cleanup"
    main_path.write_text(harness, encoding="utf-8")

    model_source = (ROOT / "Modules/hades2/frontend/Hades2Model.swift").read_text(encoding="utf-8")
    # Same-file helpers can clear private tokens without rewriting their
    # declarations or property observers in the production model.
    model_source += """

extension Hades2TrainerModel {
    func clearPresentedNoticeForTest() { noticeToken = nil }
    func clearPresentedErrorForTest() { errorToken = nil }
}
"""
    testable_model = td / "Hades2Model.swift"
    testable_model.write_text(model_source, encoding="utf-8")

    compile_swift_test(
        games=("hades2",),
        patched={ROOT / "Modules/hades2/frontend/Hades2Model.swift": testable_model},
        harness_sources=[
            ROOT / "tests/fixtures/swift/TrainerBackendFixture.swift",
            ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
            main_path,
        ],
        output=binary,
        swiftc=SWIFTC,
        cwd=ROOT,
    )
    env = dict(os.environ)
    env["HOME"] = str(td / "home")
    (td / "home").mkdir()
    subprocess.run([str(binary)], check=True, cwd=ROOT, env=env)
