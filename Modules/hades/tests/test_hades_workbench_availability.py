# mgt-test: macos hades.workbench_availability hades_native_numeric_coverage_ok
"""Hades I discovery, ownership affordances and navigation-only search.

Pass --compare-edit-timing to benchmark the three historical presentation
variants instead of running the functional workbench cases. This comparison
prints timings; it does not gate AppKit behavior or test a latency threshold.
"""


import json
import os
import shutil
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / "tests"), str(ROOT / "Tools")]
from manifest_contract import HOST_PROTOCOL_VERSION
from macos_fixture_policy import FixtureWorker, launch_fixture, native_numeric_contract
from swiftpm_offline_fixture import build_offline_fixture

from hades_journey_budgets import JOURNEY_BUDGETS

NATIVE_NUMERIC_COVERAGE = native_numeric_contract(__file__)


arguments = sys.argv[1:]
if arguments not in ([], ["--compare-edit-timing"]):
    raise SystemExit(f"Usage: {Path(__file__).name} [--compare-edit-timing]")
compare_edit_timing = bool(arguments)

MODULE_VERSION = json.loads((ROOT / "Modules/hades/module.json").read_text())["protocolVersion"]

WORKER = r'''
import json, pathlib, sys, time
log = pathlib.Path(__file__).with_suffix(".commands.jsonl")
for raw in sys.stdin:
    req = json.loads(raw)
    with log.open("a", encoding="utf-8") as handle:
        handle.write(json.dumps(req, sort_keys=True) + "\n")
    command = req["command"]
    hold = log.with_suffix(".hold_" + command)
    held = hold.exists()
    if held:
        hold.unlink()
        release = log.with_suffix(".release_" + command)
        deadline = time.monotonic() + 20
        while not release.exists() and time.monotonic() < deadline:
            time.sleep(.001 if log.parent.name.startswith("timing-") else .01)
        assert release.exists(), "fixture never released " + command
        release.unlink()
        if log.parent.name.startswith("timing-"):
            time.sleep(.020)  # Identical simulated ACK delay for every variant.
    result = {
        "type": "result", "id": req["id"], "protocolVersion": HOST_VERSION,
        "moduleProtocolVersion": MODULE_VERSION, "gameID": "hades", "ok": True, "result": {},
    }
    snapshot = log.with_suffix(".snapshot")
    held_edit = held and command in ("set_feature", "set_boon_rarity")
    if (command == "status" or held_edit) and snapshot.exists():
        result["result"] = json.loads(snapshot.read_text(encoding="utf-8"))
    elif command == "set_boon_rarity" and not held:
        params = req["params"]
        result["result"] = {
            "connected": False, "heroReady": False,
            "boonRarityTarget": params["target"], "boonForceLegendary": params["forceLegendary"],
        }
    elif held_edit:
        result.pop("result")
        result.update(ok=False, error={"code": "fixture_refused_toggle", "presentation": "hades.error.invalidValue"})
    print(json.dumps(result), flush=True)
'''

HARNESS = r'''
import AppKit
import Combine
import Darwin
import Foundation
import SwiftUI

func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

func wait(_ reason: String, _ test: () -> Bool) {
    let end = Date().addingTimeInterval(4)
    while Date() < end && !test() { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
    check(test(), reason)
}

// A counter isolates the native action guard from the model's own refusal.
// A real Return equivalent must activate the same control on both sides.
private struct KeyboardActionProbe: View {
    let model: HadesModel
    let perform: () -> Void
    var body: some View {
        TrainerSecondaryActionButton(title: "Test Return", enabled: model.shortcutUnavailableReason(.openSellTraits, for: .presentation) == nil, action: perform)
            .environment(\.trainerActionPause, model.settingPause)
            .keyboardShortcut(.defaultAction)
    }
}

@MainActor
@main struct HadesAvailabilityJourney {
    static func main() {
        let worker = URL(fileURLWithPath: CommandLine.arguments[1])
        let python = URL(fileURLWithPath: CommandLine.arguments[2])
        let caseName = CommandLine.arguments[3]
        let occupied = caseName == "nonowner"
        let commandLog = worker.deletingPathExtension().appendingPathExtension("commands.jsonl")
        let hostLog = worker.deletingPathExtension().appendingPathExtension("log")
        let phaseFile = worker.deletingLastPathComponent().appendingPathComponent("native-phase.txt")
        func phase(_ name: String) {
            try! "\(caseName): \(name)".write(to: phaseFile, atomically: true, encoding: .utf8)
        }
        phase("startup")
        var feedback: [TrainerHotkeyFeedback] = []
        let session = TrainerBackendSession(
            client: BackendClient(process: BackendProcess(executableURL: python, argumentsPrefix: ["-u"], forceKillDelay: 0.1)),
            acquireTargetOwnership: occupied ? { .occupied(ownerPID: 100) } : nil
        )
        let model = makeFixtureModel(HadesGameModule.self, session: session, logSink: TrainerLogSink(url: hostLog),
            backendScriptURL: worker) {
            HadesModel(services: $0, defaults: InMemoryDefaults(),
                runLogDirectoryURL: worker.deletingLastPathComponent(), hotkeyFeedback: { feedback.append($0) })
        }
        defer { session.stop() }
        wait("worker idle") { model.backendAvailable && model.hostActionsEnabled }
        func commands() -> [String] {
            let text = (try? String(contentsOf: commandLog, encoding: .utf8)) ?? ""
            return text.split(separator: "\n").compactMap {
                (try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])?["command"] as? String
            }
        }

        let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
        localization.registerModulePresentation(prefix: HadesGameModule.presentationKeyPrefix,
                                              resolver: HadesGameModule.presentationText)
        localization.language = .en
        let search = HadesGameModule.workbenchSearch(model: model)!
        let coldModel = makeFixtureModel(HadesGameModule.self, session: TrainerBackendSession(bundledFor: HadesGameModule.descriptor),
            logSink: TrainerLogSink(url: hostLog)) {
            HadesModel(services: $0, defaults: InMemoryDefaults(),
                runLogDirectoryURL: worker.deletingLastPathComponent())
        }
        // A retired room may not supply a Hero or last-seen values. A subsequent
        // loaded-save observation can independently restore permanent resources.
        do {
            let data = Data(#"{"connected":true,"heroReady":false,"resourcesReady":true,"health":0,"lastRuntimeObservation":{"heroReady":true,"health":47}}"#.utf8)
            let dto = try! JSONDecoder().decode(HadesObservation.self, from: data)
            let loading = HadesSceneProjection(dto, waitingScene: "loading", loaded: true, ownerRead: true,
                hadReadyResources: false, recovering: false, requiresTargetRestart: false)
            let settled = HadesSceneProjection(dto, waitingScene: nil, loaded: true, ownerRead: true,
                hadReadyResources: false, recovering: false, requiresTargetRestart: false)
            check(loading.resourcesReady && !loading.heroReady && loading.lastHero == nil,
                  "a loading room exposed a retired Hero or suppressed the loaded save")
            check(HadesHeroValues.project(dto, ready: false, lastHero: settled.lastHero).health == 47,
                  "zero placeholder replaced last observed health")
            let heroReadback = HadesHeroValues()
            check(heroReadback.source(for: [.health], ready: false) == .unavailable, "empty hero described as observed")
            heroReadback.apply(dto, ready: false, lastHero: settled.lastHero)
            check(heroReadback.health == 47 && heroReadback.editorValue(.health, ready: false) == nil
                  && heroReadback.source(for: [.health, .maxHealth], ready: false) == .historical("47 / —"),
                  "older hero sample was lost or shown in the current editor")
            let partial = Data(#"{"connected":true,"heroReady":true,"health":48,"rerolls":0}"#.utf8)
            let ready = try! JSONDecoder().decode(HadesObservation.self, from: partial)
            heroReadback.apply(ready, ready: true, lastHero: settled.lastHero)
            check(heroReadback.editorValue(.health, ready: true) == 48 && heroReadback.source(for: [.health], ready: true) == .sample,
                  "a newer current sample did not replace the historical sample")
            check(heroReadback.rerolls == 0 && heroReadback.source(for: [.rerolls], ready: true) == .sample
                    && heroReadback.source(for: [.money], ready: true) == .unavailable,
                  "missing field was labeled current or a present zero was lost")
            let disconnected = Data(#"{"connected":false,"heroReady":false,"lastRuntimeObservation":{"heroReady":true,"health":47}}"#.utf8)
            let detached = try! JSONDecoder().decode(HadesObservation.self, from: disconnected)
            let detachedScene = HadesSceneProjection(detached, waitingScene: nil, loaded: true, ownerRead: true,
                hadReadyResources: false, recovering: false, requiresTargetRestart: false)
            heroReadback.apply(detached, ready: detachedScene.heroReady, lastHero: detachedScene.lastHero)
            check(heroReadback.health == 47 && heroReadback.editorValue(.health, ready: detachedScene.heroReady) == nil
                  && heroReadback.source(for: [.health], ready: detachedScene.heroReady) == .historical("47"),
                  "detached telemetry was discarded or put back in a current editor")
            // A target change retires even the historical sample: nothing is left to present.
            heroReadback.clearRuntime()
            let heroFields: [HadesHeroValue] = [.health, .maxHealth, .money, .rerolls, .godGauge]
            check(heroFields.allSatisfy { heroReadback.observed($0) == nil && heroReadback.editorValue($0, ready: true) == nil }
                  && heroReadback.source(for: [.health, .maxHealth], ready: false) == .unavailable
                  && heroReadback.source(for: heroFields, ready: true) == .unavailable,
                  "a retired hero sample was still presented after clearRuntime")
        }
        let coldSearch = HadesGameModule.workbenchSearch(model: coldModel)!
        check(coldModel.workbenchDisplay.resources.count == 7 && !coldModel.backendAvailable,
              "packaged permanent resource count with no worker: \(coldModel.workbenchDisplay.resources.count)")
        for (language, query, title) in [
            (TrainerPresentationLanguage.en, "宝石", "Gemstones"),
            (.zhCN, "Gemstones", "宝石"),
        ] {
            localization.language = language
            let matching = coldSearch.search(query, localization).first { $0.id == "resource.Gems" }
            check(coldModel.workbenchDisplay.matchingResources(query).map(\.id).contains("Gems"),
                  "detached resource picker did not find Gems under either shipped name")
            check(matching?.title == title && matching?.isAvailable == false,
                  "cold search did not find the packaged resource under its active-language label")
        }
        localization.language = .en
        func result(_ id: String) -> TrainerWorkbenchSearchCatalog.Result {
            guard let entry = HadesWorkbenchCatalog.entries.first(where: { $0.id == id }),
                  let result = search.search(localization.string(entry.titleKey), localization).first(where: { $0.id == id })
            else { fatalError("Search did not discover \(id)") }
            return result
        }

        let speedResult = result("hades.gameSpeed")
        check(speedResult.sectionID == HadesWorkbenchSection.common.id
              && speedResult.icon == HadesShortcutAction.decreaseGameSpeed.icon
              && speedResult.icon == HadesShortcutAction.increaseGameSpeed.icon,
              "Game Speed search must lead to Common Controls with the same icon as both shortcuts")

        let sell = HadesShortcutAction.openSellTraits
        let fish = HadesShortcutAction.generateFishing
        let chaos = HadesShortcutAction.generateChaosGate
        func observe(roomAllowsActions: Bool, scene: String = "run") {
            var observation: [String: Any] = [
                "connected": true, "pid": 77, "heroReady": true, "resourcesReady": true, "scene": scene,
                "target": ["heroId": "run:hero:1"], "health": 80, "resources": ["Gems": 12],
                "features": ["boonRarityEnabled": true],
                "canOpenSellTraits": roomAllowsActions,
            ]
            if scene == "run" {
                observation["world"] = [
                    "roomId": "room:1", "doors": [], "objects": [], "canFish": roomAllowsActions,
                    "fishingReason": "rod", "canChaos": roomAllowsActions, "chaosReason": "occupied",
                ] as [String: Any]
            }
            model.applyBackendPayload(observation)
            check(model.connected && model.heroReady && model.resourcesReady && model.scene == scene
                      && (model.rooms.world != nil) == (scene == "run"),
                  "fixture did not reach a positive observation in \(scene)")
        }
        let traitMutations = [
            "hades.setLevel", "hades.setRarity", "hades.remove", "hades.remainingUses", "hades.apply",
            "hades.activateBlessing", "hades.expireEffect", "hades.refreshEffect",
        ]
        func checkObservationScope() {
            phase("mount observation workbench")
            _ = NSApplication.shared.setActivationPolicy(.prohibited)
            enableNativeAccessibility()
            let observationWorker = worker.deletingLastPathComponent().appendingPathComponent("observation.py")
            do { try FileManager.default.copyItem(at: worker, to: observationWorker) }
            catch { fatalError("Cannot stage observation worker: \(error)") }
            let observationLog = observationWorker.deletingPathExtension().appendingPathExtension("commands.jsonl")
            var shortcutResponses: [TrainerHotkeyFeedback] = []
            let observationSession = TrainerBackendSession(
                client: BackendClient(process: BackendProcess(executableURL: python, argumentsPrefix: ["-u"], forceKillDelay: 0.1), maxQueueDepth: 1))
            let observationLocalization = TrainerLocalizationStore(defaults: InMemoryDefaults())
            observationLocalization.language = .en
            let context = TrainerGameContext<HadesGameModule>(
                session: observationSession, backendScriptURL: observationWorker,
                logSink: TrainerLogSink(url: worker.deletingLastPathComponent().appendingPathComponent("observation.log")),
                targetMonitor: TrainerTargetProcessMonitor(snapshot: {
                    .init(isRunning: false, launchGeneration: 0)
                }), localization: observationLocalization,
                makeModel: { HadesModel(services: $0, defaults: InMemoryDefaults(),
                    runLogDirectoryURL: observationWorker.deletingLastPathComponent(),
                    hotkeyFeedback: { shortcutResponses.append($0) }) })
            defer { observationSession.stop() }
            let observed = context.model
            HadesSidebarProbe.sellTitle = observationLocalization.string("hades.open")
            let page = AnyTrainerGameContext(context)
            var hostPublishes = 0
            let subscription = context.objectWillChange.sink { _ in hostPublishes += 1 }
            defer { subscription.cancel() }
            wait("observation fixture startup") { observed.backendAvailable && !observed.busy }
            let application = TrainerApplicationCoordinator(contexts: [page], localization: observationLocalization)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 2650),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: TrainerGamePages(application: application)
                .environmentObject(observationLocalization).trainerTheme(.standard))
            window.contentView = host
            defer { window.close() }
            let expected = ["HadesView", "HadesValuesSection", "HadesCommonControlsSection",
                            "HadesBoonsSection", "HadesResourcesSection", "HadesRoomsPanel",
                            "HadesManagementSection"]
            wait("workbench observation: all views mounted") {
                host.layoutSubtreeIfNeeded()
                return expected.allSatisfy { HadesSectionProbe.counts[$0, default: 0] > 0 }
            }

            func settle() {
                var previous = HadesSectionProbe.counts
                var quietSince = ProcessInfo.processInfo.systemUptime
                wait("workbench observation: view evaluations settled") {
                    host.layoutSubtreeIfNeeded()
                    let now = ProcessInfo.processInfo.systemUptime
                    if previous != HadesSectionProbe.counts {
                        previous = HadesSectionProbe.counts
                        quietSince = now
                    }
                    return now - quietSince > 0.10
                }
            }
            func condition(_ label: String, _ test: () -> Bool) {
                wait(label) {
                    host.layoutSubtreeIfNeeded()
                    return test()
                }
            }
            func startRefresh(_ label: String, foreground: Bool = false) {
                let hold = observationLog.deletingPathExtension().appendingPathExtension("hold_status")
                try! Data().write(to: hold)
                if foreground { observed.hostDidBecomeActive() } else { observed.refreshFromHost() }
                condition(label + " reached the worker") {
                    observed.busy && !FileManager.default.fileExists(atPath: hold.path)
                }
            }
            func finishRefresh() {
                try! Data().write(to: observationLog.deletingPathExtension().appendingPathExtension("release_status"))
                condition("the held Refresh settled") { !observed.busy }
                settle()
            }
            func healthPayload(_ value: Int, features: [String: Any] = [:],
                               active: [String: Bool] = [:], dormant: [String: Bool] = [:]) {
                observed.applyBackendPayload([
                    "connected": true, "pid": 77, "heroReady": true, "resourcesReady": true,
                    "scene": "run", "target": ["heroId": "run:hero:fixture"], "health": value,
                    "resources": ["Gems": 12], "canOpenSellTraits": true, "features": features,
                    "activeFeatures": active, "dormantFeatures": dormant,
                ])
            }

            let snapshot = observationLog.deletingPathExtension().appendingPathExtension("snapshot")
            if caseName.hasPrefix("timing-") {
                phase("compare edit presentation timing")
                // Each process tests one setting, keeping its window, model and
                // worker mounted. Compare matched triples, not separate launches.
                let key = String(caseName.dropFirst("timing-".count))
                guard let feature = HadesFeature(rawValue: key) else { fatalError("unknown timing setting") }
                let hold = observationLog.deletingPathExtension().appendingPathExtension("hold_set_feature")
                let release = observationLog.deletingPathExtension().appendingPathExtension("release_set_feature")
                func render(_ label: String, until ready: () -> Bool) {
                    let deadline = ProcessInfo.processInfo.systemUptime + 4
                    repeat {
                        host.layoutSubtreeIfNeeded()
                        host.displayIfNeeded()
                        if ready() { return }
                        RunLoop.current.run(until: Date().addingTimeInterval(0.001))
                    } while ProcessInfo.processInfo.systemUptime < deadline
                    fatalError("timing probe failed to render \(label)")
                }
                func value(_ on: Bool) -> Any {
                    if feature == .invincibility { return on }
                    return on ? 1.5 : 1.0
                }
                func now() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }
                func cpu() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1_000_000 }

                // Each mode runs first, middle and last once per direction.
                // Unscored warmup, then all six permutations. No latency gate.
                let orders = [
                    ["plain", "mirror", "leaf"], ["leaf", "mirror", "plain"],
                    ["mirror", "leaf", "plain"], ["plain", "leaf", "mirror"],
                    ["leaf", "plain", "mirror"], ["mirror", "plain", "leaf"],
                ]
                for round in 0...orders.count {
                    let on = !round.isMultiple(of: 2)
                    let order = round == 0 ? orders[0] : orders[round - 1]
                    for mode in order {
                        // Clear any previous ACK, reset to identical conditions,
                        // and settle the test-only variant switch before timing.
                        HadesSidebarProbe.style.mode = mode
                        var values: [String: Any] = ["invincibility": false, "damageMultiplier": 1.0, "gameSpeed": 1.0]
                        values[key] = value(!on)
                        healthPayload(81, features: values, active: ["invincibility": feature == .invincibility && !on])
                        condition("native timing style applied") {
                            HadesSidebarProbe.renderedStyle == mode && HadesSidebarProbe.sellAdmitted == true
                        }
                        settle()
                        values[key] = value(on)
                        let response: [String: Any] = [
                            "connected": true, "pid": 77, "heroReady": true, "resourcesReady": true,
                            "scene": "run", "target": ["heroId": "run:hero:fixture"], "health": 81,
                            "resources": ["Gems": 12], "canOpenSellTraits": true, "features": values,
                            "activeFeatures": ["invincibility": feature == .invincibility && on],
                        ]
                        try! JSONSerialization.data(withJSONObject: response).write(to: snapshot)
                        try! Data().write(to: hold)
                        HadesSectionProbe.counts = [:]
                        HadesSidebarProbe.sellAdmitted = nil
                        var acknowledged: Double?
                        let startCPU = cpu(), start = now()
                        observed.setFeature(feature, value: values[key]!) { ok in
                            check(ok, "synthetic edit rejected")
                            acknowledged = now()
                        }
                        render(key + " pending") {
                            HadesSidebarProbe.sellAdmitted == false && observed.busy
                                && !FileManager.default.fileExists(atPath: hold.path)
                        }
                        let blocked = now()
                        try! Data().write(to: release)
                        render(key + " ACK") {
                            acknowledged != nil && !observed.busy && HadesSidebarProbe.sellAdmitted == true
                        }
                        let finish = now(), thread = cpu() - startCPU, ack = acknowledged!
                        if round > 0 {
                            print("hades_edit_views \(key) \(round) \(mode) \(HadesSectionProbe.counts)")
                            print("hades_edit_pair \(key) \(round) \(mode) pending=\(blocked - start) " +
                                  "reply=\(ack - blocked) restore=\(finish - ack) " +
                                  "wall=\(finish - start) cpu=\(thread)")
                        }
                    }
                }
                return
            }
            let detached: [String: Any] = [
                "connected": false, "heroReady": false, "resourcesReady": false, "status": "disconnected",
                "features": ["damageMultiplier": 1.5, "invincibility": false, "boonRarityEnabled": false,
                             "resourceMultiplier": 2],
                "activeFeatures": [String: Bool](), "dormantFeatures": [String: Bool](),
            ]
            func sidebarButton(_ key: String) -> NativeAccessibilityControl? {
                namedNativeControl(host, role: "AXButton", name: observationLocalization.string(key))
            }
            if caseName.hasSuffix("-offline") {
                try! JSONSerialization.data(withJSONObject: detached).write(to: snapshot)
                settle()
                // The first request also settles the just-mounted Host layout.
                // Measure that first pass separately from steady Refresh.
                HadesSectionProbe.counts = [:]
                hostPublishes = 0
                startRefresh("first detached Refresh")
                finishRefresh()
                check(observed.settings.number(.damageMultiplier) == 1.5, "Refresh did not decode the detached snapshot")
                print("hades_observation first_detached_refresh counts=\(HadesSectionProbe.counts.values.sorted()) host_publishes=\(hostPublishes)")
                // Observe the same unchanged Refresh and use its real dimming
                // as the pixel contrast; do not repeat the request just for paint.
                let startKey = sidebarButton("host.launchGame") != nil ? "host.launchGame" : "host.connectGame"
                let offlineKeys = [startKey, "host.refreshStatus"]
                check(offlineKeys.allSatisfy { sidebarButton($0)?.enabled == true }, "offline sidebar was not ready")
                let header = nativeAccessibilityControls(host).first { $0.identifier == "host.game.hades" }!
                let samples = ([header] + offlineKeys.map { sidebarButton($0)! }).map { SettingEditPaint(host, $0) }
                HadesSectionProbe.counts = [:]
                HadesSectionProbe.sellStates = []
                hostPublishes = 0
                startRefresh("detached Refresh")
                RunLoop.current.run(until: Date().addingTimeInterval(0.38))
                let busyPaint = samples.map { $0.delta() }
                check(busyPaint.allSatisfy { $0 > 0 }, "Refresh must change sidebar paint: \(busyPaint)")
                finishRefresh()
                let refresh = HadesSectionProbe.counts
                print("hades_observation detached_refresh \(refresh.sorted { $0.key < $1.key }) host_publishes=\(hostPublishes)")
                check(hostPublishes > 0, "the Host did not receive actual request activity")
                check(refresh.filter { $0.key != "HadesManagementSection" }.isEmpty && HadesSectionProbe.sellStates.isEmpty,
                      "an unchanged detached Refresh re-evaluated gameplay sections: \(refresh)")
                RunLoop.current.run(until: Date().addingTimeInterval(0.30))
                phase("offline settings paint and input")
                // Offline edits reserve the worker just like connected ones. The
                // header's only changing pixels during Refresh are the status dot.
                let offlineHold = observationLog.deletingPathExtension().appendingPathExtension("hold_set_feature")
                let offlineRelease = observationLog.deletingPathExtension().appendingPathExtension("release_set_feature")
                try! Data().write(to: offlineHold)
                observed.setFeature(.invincibility, value: true)
                condition("offline toggle reached the worker") {
                    observed.busy && !FileManager.default.fileExists(atPath: offlineHold.path)
                }
                for delay in [0.09, 0.30] {
                    RunLoop.current.run(until: Date().addingTimeInterval(delay))
                    let edits = samples.map { $0.delta() }
                    check(zip(edits, busyPaint).allSatisfy { $0 * 3 < $1 },
                          "offline toggle changed sidebar pixels: \(edits) vs Refresh \(busyPaint)")
                    check(offlineKeys.allSatisfy { sidebarButton($0)?.enabled == false },
                          "offline toggle admitted a conflicting sidebar action")
                }
                try! Data().write(to: offlineRelease)
                condition("offline sidebar did not recover") {
                    !observed.busy && offlineKeys.allSatisfy { sidebarButton($0)?.enabled == true }
                }
                return
            }

            phase("connected Refresh and observation scope")
            healthPayload(80)
            condition("the rendered Sell Boons action enabled") { HadesSectionProbe.sellStates.last == true }
            settle()
            let disconnect = "host.disconnectGame", refreshKey = "host.refreshStatus"
            condition("connected sidebar actions rendered") {
                sidebarButton(disconnect)?.enabled == true && sidebarButton(refreshKey)?.enabled == true
            }
            // Ready admission precedes the sidebar's connection transition.
            // Sample the steady painted frame, not the transitioning label/dot.
            RunLoop.current.run(until: Date().addingTimeInterval(0.38))
            let connectedHeader = nativeAccessibilityControls(host).first { $0.identifier == "host.game.hades" }!
            let connectedSamples = [connectedHeader, sidebarButton(disconnect)!, sidebarButton(refreshKey)!]
                .map { SettingEditPaint(host, $0) }
            HadesSectionProbe.counts = [:]
            HadesSectionProbe.sellStates = []
            hostPublishes = 0
            startRefresh("activation probe", foreground: true)
            check(observed.canAcceptRuntimeAction && !observed.settingPause.visiblyBlocked
                    && observed.shortcutUnavailableReason(.openSellTraits) == nil,
                  "activation probe disabled an unrelated action")
            finishRefresh()
            HadesSectionProbe.counts = [:]
            HadesSectionProbe.sellStates = []
            hostPublishes = 0
            startRefresh("connected Refresh")
            condition("the rendered Sell Boons action disabled during the request") {
                HadesSectionProbe.sellStates.last == false
            }
            check(!observed.settingPause.active, "ordinary refresh was mistaken for a setting")
            RunLoop.current.run(until: Date().addingTimeInterval(0.38))
            let connectedBusyPaint = connectedSamples.map { $0.delta() }
            check(connectedBusyPaint.allSatisfy { $0 > 0 }, "connected Refresh must change sidebar paint: \(connectedBusyPaint)")
            finishRefresh()
            condition("the rendered Sell Boons action restored after reply") { HadesSectionProbe.sellStates.last == true }
            let connectedRefresh = HadesSectionProbe.counts
            print("hades_observation connected_refresh \(connectedRefresh.sorted { $0.key < $1.key }) host_publishes=\(hostPublishes)")
            check(connectedRefresh["HadesView"] == nil
                    && connectedRefresh["HadesValuesSection"] == nil
                    && connectedRefresh["HadesCommonControlsSection"] == nil,
                  "connected Refresh re-evaluated the page or unrelated sections: \(connectedRefresh)")

            HadesSectionProbe.counts = [:]
            hostPublishes = 0
            healthPayload(81)
            condition("a health change updated the Values section") {
                HadesSectionProbe.counts["HadesValuesSection", default: 0] > 0
            }
            settle()
            let health = HadesSectionProbe.counts
            print("hades_observation health_delta \(health.sorted { $0.key < $1.key }) host_publishes=\(hostPublishes)")
            check(Set(health.keys) == ["HadesValuesSection"] && hostPublishes == 0,
                  "health re-evaluated unrelated views or published the Host: \(health) / \(hostPublishes)")
            func checkFeatureChange(_ label: String, section: String? = nil, _ change: () -> Void) {
                HadesSectionProbe.counts = [:]
                hostPublishes = 0
                change()
                if let section {
                    condition(label) { HadesSectionProbe.counts[section, default: 0] > 0 }
                }
                settle()
                let counts = HadesSectionProbe.counts
                print("hades_observation \(label) \(counts.sorted { $0.key < $1.key }) host_publishes=\(hostPublishes)")
                check(Set(counts.keys) == Set(section.map { [$0] } ?? []) && hostPublishes == 0,
                      "\(label) re-evaluated unrelated sections: \(counts) / \(hostPublishes)")
            }

            var features: [String: Any] = ["damageMultiplier": 2]
            checkFeatureChange("damage_delta", section: "HadesValuesSection") { healthPayload(81, features: features) }
            checkFeatureChange("identical_snapshot") { healthPayload(81, features: features) }
            features["boonRarityEnabled"] = true
            checkFeatureChange("boon_rarity_delta", section: "HadesBoonsSection") { healthPayload(81, features: features) }
            features["resourceMultiplier"] = 3
            checkFeatureChange("resource_multiplier_delta", section: "HadesResourcesSection") { healthPayload(81, features: features) }
            features["invincibility"] = true
            checkFeatureChange("common_desired_delta", section: "HadesCommonInvincibilityRow") { healthPayload(81, features: features) }
            checkFeatureChange("common_active_delta", section: "HadesCommonInvincibilityRow") {
                healthPayload(81, features: features, active: ["invincibility": true])
            }
            check(observed.settings.isActive(.invincibility), "the isolated feature lost active observation")
            checkFeatureChange("common_dormant_delta", section: "HadesCommonInvincibilityRow") {
                healthPayload(81, features: features, dormant: ["invincibility": true])
            }
            check(!observed.settings.isActive(.invincibility) && observed.settings.isDormant(.invincibility),
                  "the isolated feature retained active or lost dormant observation")

            let hold = observationLog.deletingPathExtension().appendingPathExtension("hold_set_feature")
            let release = observationLog.deletingPathExtension().appendingPathExtension("release_set_feature")
            healthPayload(81, features: ["invincibility": false])
            settle()
            func sellButton() -> NativeAccessibilityControl? {
                namedNativeControl(host, role: "AXButton", name: observationLocalization.string("hades.open"))
            }
            condition("Sell starts enabled") { sellButton()?.enabled == true }
            let ack: [String: Any] = [
                "connected": true, "pid": 77, "heroReady": true, "resourcesReady": true,
                "scene": "run", "target": ["heroId": "run:hero:fixture"], "health": 81,
                "resources": ["Gems": 12], "canOpenSellTraits": true,
                "features": ["invincibility": true], "activeFeatures": ["invincibility": true],
            ]
            // Read the actual bordered button from the hosted page, not a
            // proxy view or a body evaluation. Calibrate against a genuine
            // eligibility loss on the same machine, scale and appearance.
            phase("connected settings paint and input")
            let sell = SettingEditPaint(host, sellButton()!)
            var unavailable = ack
            unavailable["features"] = ["invincibility": false]
            unavailable["activeFeatures"] = [String: Bool]()
            unavailable["canOpenSellTraits"] = false
            observed.applyBackendPayload(unavailable)
            condition("Sell disabled when a room loses eligibility") { sellButton()?.enabled == false }
            settle()
            let disabledDelta = sell.delta()
            check(disabledDelta > 0, "Sell capture did not distinguish a genuinely disabled button")
            func checkPaint(_ label: String) {
                let edits = connectedSamples.map { $0.delta() }
                check(zip(edits, connectedBusyPaint).allSatisfy { $0 * 3 < $1 },
                      "connected \(label) changed sidebar pixels: \(edits) vs Refresh \(connectedBusyPaint)")
                let difference = sell.delta()
                print("sell_render \(label) delta=\(difference) disabled=\(disabledDelta)")
                check(difference * 3 < disabledDelta, "Sell visibly changed during \(label)")
            }
            healthPayload(81, features: ["invincibility": false])
            condition("Sell enabled after eligibility restored") { sellButton()?.enabled == true }
            settle()
            checkPaint("baseline")
            func checkHeld(_ label: String, since start: TimeInterval) {
                for duration in [0.09, 0.38] {
                    let remaining = duration - (ProcessInfo.processInfo.systemUptime - start)
                    if remaining > 0 { RunLoop.current.run(until: Date().addingTimeInterval(remaining)) }
                    checkPaint("\(label) \(duration)s")
                    check(observed.busy && !observed.canAcceptRuntimeAction && sellButton()?.enabled == false,
                          "Sell must block immediately and throughout \(label)")
                }
            }
            let untouched = ["HadesBoonsSection", "HadesResourcesSection", "HadesRoomsPanel"]

            // Keep each edit and its reply together, independently of the
            // native keyboard, pointer and queued-toggle journey.
            let edits: [String]
            if caseName.hasSuffix("-rarity") {
                edits = ["legendary", "duo", "reject"]
            } else if caseName.hasSuffix("-values") {
                edits = ["speed", "damage"]
            } else {
                edits = []
            }
            if !edits.isEmpty {
                let sectionPasses = HadesSidebarProbe.sectionPasses
                // Rarity has its own queue, while numeric values have no
                // Boolean pending intent. Exercise both kinds of settlement.
                var settings: [String: Any] = ["invincibility": true, "boonRarityEnabled": true,
                                               "gameSpeed": 1.0, "damageMultiplier": 1.0]
                var current = ack
                current["features"] = settings
                current["boonRarityTarget"] = "Heroic"
                current["boonForceLegendary"] = false
                current["boonForceDuo"] = false
                observed.applyBackendPayload(current)
                settle()
                for edit in edits {
                    phase("connected edit: \(edit)")
                    let rarity = edit != "speed" && edit != "damage"
                    let command = rarity ? "set_boon_rarity" : "set_feature"
                    let holdEdit = observationLog.deletingPathExtension().appendingPathExtension("hold_" + command)
                    let releaseEdit = observationLog.deletingPathExtension().appendingPathExtension("release_" + command)
                    let reject = edit == "reject"
                    if !reject {
                        if rarity {
                            current["boonForceLegendary"] = edit == "legendary"
                            current["boonForceDuo"] = edit == "duo"
                        } else {
                            settings[edit == "speed" ? "gameSpeed" : "damageMultiplier"] = 1.5
                            current["features"] = settings
                        }
                        try! JSONSerialization.data(withJSONObject: current).write(to: snapshot)
                    }
                    try! Data().write(to: holdEdit)
                    var success: Bool?
                    HadesSectionProbe.counts = [:]
                    let start = ProcessInfo.processInfo.systemUptime
                    if rarity {
                        observed.setBoonRarity(target: "Heroic", forceLegendary: edit != "duo",
                                               forceDuo: edit == "duo") { success = $0 }
                        check(observed.settings.effectiveBoonForceLegendary == (edit != "duo")
                              && observed.settings.effectiveBoonForceDuo == (edit == "duo"), "lost pending \(edit) feedback")
                    } else {
                        let feature: HadesFeature = edit == "speed" ? .gameSpeed : .damageMultiplier
                        let field = feature == .gameSpeed ? TrainerPercentField.gameSpeed
                            : HadesWorkbenchPercent.fields[feature.rawValue]!
                        let factor = try! field.parse("150%")
                        check(factor == 1.5, "parsed the edited percent into the wrong Hades unit")
                        observed.setFeature(feature, value: factor) { success = $0 }
                    }
                    condition(edit + " held by worker") {
                        observed.busy && !FileManager.default.fileExists(atPath: holdEdit.path)
                    }
                    checkHeld(edit, since: start)
                    let unrelated = untouched.filter { !rarity || $0 != "HadesBoonsSection" }
                    check(unrelated.allSatisfy { HadesSectionProbe.counts[$0, default: 0] == 0 },
                          "an unrelated section observed \(edit): \(HadesSectionProbe.counts)")
                    if reject {
                        var lost = current
                        lost["canOpenSellTraits"] = false
                        observed.applyBackendPayload(lost)
                        settle()
                        check(sell.delta() * 2 > disabledDelta && sellButton()?.enabled == false,
                              "temporary input barrier masked a real eligibility change")
                        observed.applyBackendPayload(current)
                        settle()
                        checkPaint("eligibility recovered during pending edit")
                        check(sellButton()?.enabled == false, "restoring eligibility bypassed the pending edit")
                    }
                    try! Data().write(to: releaseEdit)
                    condition(edit + " settled") { success == !reject && !observed.busy && sellButton()?.enabled == true }
                    settle()
                    if !reject { try! FileManager.default.removeItem(at: snapshot) }
                    checkPaint(edit + " settled")
                    if !reject {
                        check(unrelated.allSatisfy { HadesSectionProbe.counts[$0, default: 0] == 0 },
                              "an unrelated section observed the \(edit) ACK: \(HadesSectionProbe.counts)")
                    }
                    check(!observed.settingPause.active && observed.canOpenSellTraitsAction
                          && HadesSidebarProbe.sectionPasses == sectionPasses, "bad recovery or sidebar redraw for \(edit)")
                    if rarity {
                        check(observed.settings.effectiveBoonForceLegendary == (edit == "legendary")
                              && observed.settings.effectiveBoonForceDuo == (edit != "legendary"), "bad rarity ACK/rollback: \(edit)")
                    } else {
                        let feature: HadesFeature = edit == "speed" ? .gameSpeed : .damageMultiplier
                        let field = feature == .gameSpeed ? TrainerPercentField.gameSpeed
                            : HadesWorkbenchPercent.fields[feature.rawValue]!
                        let writes = try! String(contentsOf: observationLog, encoding: .utf8)
                            .split(separator: "\n").compactMap {
                                (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any]
                            }
                        let params = writes.last { $0["command"] as? String == "set_feature" }?["params"]
                            as? [String: Any]
                        check(params?["feature"] as? String == feature.rawValue && params?["value"] as? Double == 1.5,
                              "150% did not reach the worker as factor 1.5: \(edit)")
                        let readback = observed.settings.number(feature)
                        check(readback == 1.5 && field.display(readback) == "150%", "missing numeric ACK: \(edit)")
                    }
                }
                if caseName.hasSuffix("-values") { print("hades_native_numeric_coverage_ok") }
                return
            }

            phase("connected toggle input and acknowledgement")
            var keyPresses = 0
            let keyWindow = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 250, height: 80),
                                     styleMask: [.titled], backing: .buffered, defer: false)
            keyWindow.isReleasedWhenClosed = false
            let keyHost = NSHostingView(rootView: KeyboardActionProbe(model: observed) { keyPresses += 1 }
                .environmentObject(observationLocalization).trainerTheme(.standard))
            keyWindow.contentView = keyHost
            keyWindow.makeKeyAndOrderFront(nil)
            defer { keyWindow.close() }
            func keyButton() -> NativeAccessibilityControl? {
                keyHost.layoutSubtreeIfNeeded()
                return namedNativeControl(keyHost, role: "AXButton", name: "Test Return")
            }
            func sendReturn() {
                let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: keyWindow.windowNumber,
                    context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
                if !keyWindow.performKeyEquivalent(with: event) { keyWindow.sendEvent(event) }
            }
            condition("native keyboard control ready") { keyButton()?.enabled == true }
            sendReturn()
            condition("Return reached the enabled action") { keyPresses == 1 }

            try! JSONSerialization.data(withJSONObject: ack).write(to: snapshot)
            try! Data().write(to: hold)
            HadesSectionProbe.counts = [:]
            HadesSectionProbe.sellStates = []
            HadesSectionProbe.switchStates = []
            let sectionPasses = HadesSidebarProbe.sectionPasses
            let pagePasses = HadesSidebarProbe.pagePasses
            hostPublishes = 0
            check(sectionPasses > 0 && sidebarButton(disconnect)?.enabled == true
                  && sidebarButton(refreshKey)?.enabled == true, "connected sidebar not mounted")
            let sentBefore = try! String(contentsOf: observationLog, encoding: .utf8).split(separator: "\n").count
            var accepted: Bool?
            let started = ProcessInfo.processInfo.systemUptime
            observed.setFeature(.invincibility, value: true) { accepted = $0 }
            check(observed.settingPause.active && !observed.canAcceptRuntimeAction
                  && observed.shortcutUnavailableReason(.openSellTraits, for: .presentation) == nil
                  && !observed.openSellTraits(), "submission did not synchronously reserve the worker")
            condition("connected toggle held") {
                observed.busy && !FileManager.default.fileExists(atPath: hold.path)
            }
            checkHeld("invincibility", since: started)
            settle()
            check(observed.connected && observed.settings.isEnabled(.invincibility) && !observed.settings.isActive(.invincibility)
                  && !observed.canAcceptRuntimeAction && !observed.openSellTraits()
                  && observed.resourceEditorUnavailableReason != nil && observed.preservesResourceDraft,
                  "pending toggle admitted a competing action, lost intent or discarded the paused draft")
            check(observed.settingPause.active && sellButton()?.enabled == false,
                  "toggle must preserve appearance, not accessibility or admission")
            check(HadesSidebarProbe.deferred && sidebarButton(disconnect)?.enabled == false
                  && sidebarButton(refreshKey)?.enabled == false, "sidebar deferred input instead of visual dimming")
            let operation = observationLocalization.string(observed.operation)
            let cardID = "host.game." + HadesGameModule.descriptor.id
            check(!operation.isEmpty && operation != observed.operation.key
                  && nativeAccessibilityControls(host).contains {
                      $0.identifier == cardID && $0.valueText?.contains(operation) == true
                  }, "a stable connection indicator lost the localized operation during a held edit")
            check(keyButton()?.enabled == false, "keyboard control exposed an enabled AX action")
            sendReturn()
            _ = keyButton()?.press()
            _ = sidebarButton(disconnect)?.press()
            _ = sidebarButton(refreshKey)?.press()
            _ = sellButton()?.press()
            let click = NSPoint(x: sell.rect.midX, y: sell.rect.midY)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: host.convert(click, to: nil),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
                window.sendEvent(event)
            }
            observed.performShortcut(HadesShortcutAction.openSellTraits.rawValue)
            check(shortcutResponses == [.rejected], "the shortcut bypassed pending input admission")
            check(keyPresses == 1, "Return or AX bypassed the native action barrier")
            let heldViews = HadesSectionProbe.counts
            try! Data().write(to: release)
            condition("connected toggle acknowledged") { accepted == true && !observed.busy }
            settle()
            try! FileManager.default.removeItem(at: snapshot)
            print("connected_toggle held=\(heldViews) all=\(HadesSectionProbe.counts) sell=\(HadesSectionProbe.sellStates) switch=\(HadesSectionProbe.switchStates)")
            check(observed.settings.isActive(.invincibility) && observed.canOpenSellTraitsAction
                  && !HadesSectionProbe.switchStates.isEmpty && HadesSectionProbe.switchStates.allSatisfy { $0 }
                  && HadesSectionProbe.counts["HadesView"] == nil,
                  "connected switch regressed or page re-evaluated during a confirmed toggle")
            // The page frame owns the page environment. Rebuilding it updates
            // every control, even when no section body runs.
            check(hostPublishes > 0 && pagePasses > 0 && HadesSidebarProbe.pagePasses == pagePasses,
                  "a Host publication redrew the page frame: \(pagePasses) -> \(HadesSidebarProbe.pagePasses), \(hostPublishes) publications")
            check(sellButton()?.enabled == true && !observed.settingPause.active, "Sell must recover after ACK")
            check(untouched.allSatisfy { HadesSectionProbe.counts[$0, default: 0] == 0 }
                  && HadesSectionProbe.sellStates.isEmpty,
                  "an unrelated section observed an edit or its ACK: \(HadesSectionProbe.counts)")
            checkPaint("invincibility ACK")
            check(keyPresses == 1 && keyButton()?.enabled == true, "deferred activation or missing recovery")
            sendReturn()
            condition("Return reached the recovered action") { keyPresses == 2 }
            let sent = try! String(contentsOf: observationLog, encoding: .utf8)
            let toggleCommands = sent.split(separator: "\n").dropFirst(sentBefore).map {
                (try! JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any])["command"] as! String
            }
            check(toggleCommands == ["set_feature"], "a disabled button dispatched during a toggle")
            check(HadesSidebarProbe.sectionPasses == sectionPasses && !HadesSidebarProbe.deferred
                  && sidebarButton(disconnect)?.enabled == true && sidebarButton(refreshKey)?.enabled == true,
                  "a toggle rebuilt sidebar navigation or left connection controls disabled")

            observed.applyBackendPayload(detached)
            settle()
            try! Data().write(to: hold)
            HadesSectionProbe.counts = [:]
            var outcome: Bool?
            observed.setFeature(.invincibility, value: true) { outcome = $0 }
            condition("the worker holds the optimistic toggle") {
                observed.busy && observed.settings.isEnabled(.invincibility)
                    && !FileManager.default.fileExists(atPath: hold.path)
                    && HadesSectionProbe.counts["HadesCommonInvincibilityRow", default: 0] > 0
            }
            settle()
            let pending = HadesSectionProbe.counts
            check(Set(pending.keys) == ["HadesCommonInvincibilityRow"] && !observed.settings.isActive(.invincibility),
                  "a pending toggle redrew other sections or appeared active: \(pending)")
            HadesSectionProbe.counts = [:]
            try! Data().write(to: release)
            condition("the refused toggle rolled back") {
                outcome == false && !observed.busy && !observed.settings.isEnabled(.invincibility)
                    && HadesSectionProbe.counts["HadesCommonInvincibilityRow", default: 0] > 0
            }
            settle()
            let rollback = HadesSectionProbe.counts
            print("hades_observation pending \(pending) rollback \(rollback)")
            check(Set(rollback.keys) == ["HadesCommonInvincibilityRow"],
                  "a refused toggle redrew unrelated sections: \(rollback)")

            phase("queued settings and sidebar navigation")
            // The real queue holds one request during status. A refused newer
            // rarity edit must leave the older queued edit visible.
            observed.applyBackendPayload([
                "connected": false, "heroReady": false, "boonRarityTarget": "Heroic", "boonForceDuo": true,
            ])
            startRefresh("rarity queue Refresh")
            var earlier: Bool?
            var refused: Bool?
            observed.setBoonRarity(target: "Epic", forceLegendary: true, forceDuo: true) { earlier = $0 }
            check(earlier == nil && observed.settings.effectiveBoonRarityTarget == "Epic",
                  "the earlier rarity edit was not queued")
            observed.setBoonRarity(target: "Rare", forceLegendary: false, forceDuo: false) { refused = $0 }
            check(refused == false && earlier == nil && observationSession.currentStatus.errorCode == "backend_queue_full",
                  "the full queue did not refuse only the newest rarity edit")
            check(observed.settings.effectiveBoonRarityTarget == "Epic" && observed.settings.effectiveBoonForceLegendary
                    && observed.settings.effectiveBoonForceDuo && observed.settings.boonRarityTarget == "Heroic",
                  "refusing the newest rarity edit hid the earlier queued edit")
            finishRefresh()
            condition("the earlier rarity edit settled") { earlier == true && !observed.busy }
            check(observed.settings.boonRarityTarget == "Epic" && observed.settings.boonForceLegendary && observed.settings.boonForceDuo
                    && observed.settings.effectiveBoonRarityTarget == "Epic",
                  "the earlier rarity edit lost its acknowledgement or reset an omitted field")
            let common = "trainer.section." + HadesWorkbenchSection.common.id
            func commonButton() -> NativeAccessibilityControl? {
                nativeAccessibilityControls(host).first { $0.identifier == common }
            }
            check(commonButton()?.press() == true, "sidebar navigation refused an actual selection")
            condition("sidebar selection changes after a feature toggle") {
                commonButton()?.selected == true && HadesSidebarProbe.sectionPasses > sectionPasses
            }
        }

        func checkNativeReasons(occupied: Bool) {
            _ = NSApplication.shared.setActivationPolicy(.prohibited)
            localization.language = .en
            model.values.numericControlsExpanded = true
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 3000),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: HadesView(model: model)
                .environmentObject(localization).trainerTheme(.standard))
            window.contentView = host
            defer { window.close() }
            func nativeFields(in view: NSView) -> [NSTextField] {
                let current = (view as? NSTextField).map { [$0] } ?? []
                return current + view.subviews.flatMap { nativeFields(in: $0) }
            }
            let ownershipHelp = localization.string("host.liveSession.occupied")
            func percentLabel(_ name: String) -> String {
                localization.string("host.percent.accessibility", arguments: [name])
            }
            let multiplierTitle = HadesFeature.moneyMultiplier.cheatDefinition.label.resolve(using: localization)
            let damageTitle = HadesFeature.damageMultiplier.cheatDefinition.label.resolve(using: localization)
            let fields = [
                percentLabel(localization.string("hades.gameSpeed")),
                percentLabel(multiplierTitle),
                percentLabel(damageTitle),
                localization.string("hades.fishing.title") + " " + localization.string("hades.fishing.probability"),
                localization.string("hades.chaosGate.title") + " " + localization.string("hades.chaosGate.probability"),
                localization.string("hades.gainAmount"),
                localization.string("host.amount"),
            ]
            for title in fields {
                wait("native field for \(title)") {
                    host.layoutSubtreeIfNeeded()
                    return nativeFields(in: host).contains { $0.accessibilityLabel() == title }
                }
                let field = nativeFields(in: host).first { $0.accessibilityLabel() == title }!
                if occupied {
                    check(!field.isEnabled && field.toolTip == ownershipHelp && field.accessibilityHelp() == ownershipHelp,
                          "native field \(title) is missing the ownership tooltip/AXHelp")
                } else {
                    check(field.isEnabled && field.toolTip != ownershipHelp && field.accessibilityHelp() != ownershipHelp,
                          "owner's \(title) field inherited the non-owner reason")
                }
            }
            if !occupied {
                let help = "Existing enabled-field help"
                let control = NSHostingView(rootView: TrainerTextField(
                    title: "Help control", text: .constant(""), helpText: help
                ).environment(\.trainerUnavailableFieldHelp, ownershipHelp))
                window.contentView = control
                wait("native enabled field keeps its distinct help") {
                    control.layoutSubtreeIfNeeded()
                    return nativeFields(in: control).contains {
                        $0.isEnabled && $0.toolTip == help && $0.accessibilityHelp() == help
                    }
                }
            }
        }

        func checkNativeCatalogNames() {
            model.applyBackendPayload([
                "catalog": [["id": "fixture:trait", "kind": "boon", "names": ["en": "Fixture Trait", "zh-CN": "测试祝福"],
                             "descriptions": ["en": "Fixture English description", "zh-CN": "测试说明"],
                             "rarities": ["Common"], "supportsLevel": true, "acquirable": true]],
                "resourceCatalog": [["id": "Gems", "names": ["en": "Fixture Gem", "zh-CN": "测试宝石"]]],
                "worldRewards": [["id": "FixtureReward", "kind": "boon",
                                  "names": ["en": "Fixture Reward", "zh-CN": "测试奖励"],
                                  "doorAllowed": true, "group": "olympian", "section": "olympians"]],
            ])
            _ = NSApplication.shared.setActivationPolicy(.prohibited)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 3000),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: HadesView(model: model)
                .environmentObject(localization).trainerTheme(.standard))
            window.contentView = host
            defer { window.close() }
            func nativeItems(in view: NSView, id: String) -> [NSMenuItem] {
                let items = ((view as? NSPopUpButton)?.menu?.items ?? [])
                    .filter { $0.representedObject as? String == id }
                return items + view.subviews.flatMap { nativeItems(in: $0, id: id) }
            }
            for language in [TrainerPresentationLanguage.en, .zhCN] {
                localization.language = language
                host.layoutSubtreeIfNeeded()
                for (id, current, alternate) in [
                    ("Gems", "Fixture Gem", "测试宝石"),
                    ("fixture:trait", "Fixture Trait", "测试祝福"),
                    ("FixtureReward", "Fixture Reward", "测试奖励"),
                ] {
                    let (expected, other) = language == .en ? (current, alternate) : (alternate, current)
                    wait("native catalog did not display \(expected)") {
                        host.layoutSubtreeIfNeeded()
                        return nativeItems(in: host, id: id).contains { $0.title.contains(expected) }
                    }
                    let titles = nativeItems(in: host, id: id).map(\.title)
                    check(titles.allSatisfy { !$0.contains(other) },
                          "\(language.rawValue) catalog leaked second-language text for \(id): \(titles)")
                }
                let opposite = language == .en ? "测试宝石" : "Fixture Gem"
                check(search.search(opposite, localization).contains { $0.id == "resource.Gems" },
                      "opposite-language resource search stopped finding the resource")
                let oppositeTrait = language == .en ? "测试祝福" : "Fixture Trait"
                check(model.boons.catalog.first?.matches(oppositeTrait) == true,
                      "opposite-language boon search stopped matching")
            }
            localization.language = .en
        }

        func checkNativeShortcutLanes() {
            _ = NSApplication.shared.setActivationPolicy(.prohibited)
            NSApp.finishLaunching()
            enableNativeAccessibility()
            let groups = [
                ("hades.spawn.olympianBoons", "Olympian", "olympian"),
                ("hades.spawn.pickupRewards", "Pickup", "pickup"),
                ("hades.spawn.characterRewards", "Special", "special"),
            ]
            model.applyBackendPayload([
                "catalog": [], "resourceCatalog": [["id": "Gems", "names": ["en": "Gem", "zh-CN": "宝石"]]],
                "worldRewards": groups.map { _, name, group in
                    ["id": name, "kind": "consumable", "names": ["en": name, "zh-CN": name],
                     "doorAllowed": true, "group": group, "section": group] as [String: Any]
                },
            ])
            let viewportWidth = 760.0
            model.values.numericControlsExpanded = true
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: viewportWidth, height: 3000),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: HadesView(model: model)
                .frame(width: viewportWidth).environmentObject(localization).trainerTheme(.standard))
            window.contentView = host
            defer { window.close() }
            func allPopups(in view: NSView) -> [NSPopUpButton] {
                (view as? NSPopUpButton).map { [$0] } ?? view.subviews.flatMap { allPopups(in: $0) }
            }
            func nativeFields(in view: NSView) -> [NSTextField] {
                (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap { nativeFields(in: $0) }
            }
            func bounds(_ view: NSView) -> NSRect { view.convert(view.bounds, to: nil) }
            let mods = HotkeyChord.controlModifier | HotkeyChord.optionModifier
                | HotkeyChord.shiftModifier | HotkeyChord.commandModifier
            let longReward = HotkeyChord(keyCode: 111, modifiers: mods, keyLabel: "F12")
            let longMultiplier = HotkeyChord(keyCode: 103, modifiers: mods, keyLabel: "F11")
            let longRarity = HotkeyChord(keyCode: 109, modifiers: mods, keyLabel: "F10")
            // An empty in-memory chord represents the unbound layout only;
            // this fixture never loads it back from persisted shortcuts.
            let unboundReward = HotkeyChord(keyCode: 65500, modifiers: 0, keyLabel: "")
            let unboundMultiplier = HotkeyChord(keyCode: 65501, modifiers: 0, keyLabel: "")
            check(model.setShortcut(.spawnOlympian, chord: longReward) == .applied
               && model.setShortcut(.spawnPickup, chord: unboundReward) == .applied
               && model.setShortcut(.moneyMultiplierEnabled, chord: longMultiplier) == .applied
               && model.setShortcut(.resourceMultiplierEnabled, chord: unboundMultiplier) == .applied
               && model.setShortcut(.boonRarityEnabled, chord: longRarity) == .applied,
                   "could not install long and unbound fixture shortcuts")
            var problems: [String] = []
            for language in [TrainerPresentationLanguage.en, .zhCN] {
                localization.language = language
                host.layoutSubtreeIfNeeded()
                let labels = groups.map { localization.string($0.0) }
                let featureTitles = [HadesFeature.moneyMultiplier, .resourceMultiplier].map {
                    localization.string("host.percent.accessibility",
                        arguments: [$0.cheatDefinition.label.resolve(using: localization)])
                }
                let damageLabel = localization.string("host.percent.accessibility", arguments: [
                    HadesFeature.damageMultiplier.cheatDefinition.label.resolve(using: localization)
                ])
                wait("localized native Generate pickers and multiplier fields") {
                    host.layoutSubtreeIfNeeded()
                    return labels.allSatisfy { label in allPopups(in: host).contains { $0.accessibilityLabel() == label } }
                        && (featureTitles + [damageLabel]).allSatisfy { label in
                            nativeFields(in: host).contains { $0.accessibilityLabel() == label }
                        }
                }
                let pickers = labels.map { label in allPopups(in: host).first { $0.accessibilityLabel() == label }! }
                let fields = featureTitles.map { label in nativeFields(in: host).first { $0.accessibilityLabel() == label }! }
                let edges = pickers.map { bounds($0).maxX }
                let numericEdges = fields.map { bounds($0).maxX }
                let damage = nativeFields(in: host).first { $0.accessibilityLabel() == damageLabel }!
                for feature in [HadesFeature.damageMultiplier, .moneyMultiplier, .resourceMultiplier] {
                    let label = localization.string("hades.percent.restoreOriginal",
                        arguments: [feature.cheatDefinition.label.resolve(using: localization)])
                    guard let reset = namedNativeControl(host, role: "AXButton", name: label), !reset.frame.isEmpty else {
                        problems.append("\(language.rawValue) restoration button missing: \(feature.rawValue)")
                        continue
                    }
                    let available = window.convertToScreen(bounds(host)).insetBy(dx: -1, dy: -1)
                    if reset.frame.minX < available.minX || reset.frame.maxX > available.maxX {
                        problems.append("\(language.rawValue) restoration button clipped: \(feature.rawValue)")
                    }
                }
                for field in fields + [damage] {
                    let font = field.font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)
                    let textWidth = ("9999.99" as NSString).size(withAttributes: [.font: font]).width
                    if field.bounds.width < ceil(textWidth) + 8 {
                        problems.append("\(language.rawValue) percent digits do not fit: \(field.accessibilityLabel() ?? "")")
                    }
                }
                if edges.max()! - edges.min()! > 1.5 || numericEdges.max()! - numericEdges.min()! > 1.5 {
                    problems.append("\(language.rawValue) right edges: Generate \(edges), multipliers \(numericEdges)")
                }
                let rarityIDs = ["hades.feature.forceLegendary", "hades.feature.forceDuo"]
                for id in rarityIDs {
                    guard let item = nativeAccessibilityControls(host).first(where: { $0.identifier == id }),
                          !item.frame.isEmpty else { fatalError("Rarity force option missing") }
                    let available = window.convertToScreen(bounds(host)).insetBy(dx: -1, dy: -1)
                    if item.frame.minX < available.minX || item.frame.maxX > available.maxX {
                        problems.append("\(language.rawValue) rarity option clipped: \(id) \(item.frame) in \(available)")
                    }
                }
            }
            check(problems.isEmpty, problems.joined(separator: "\n"))
            let rewardLabels = groups.map { localization.string($0.0) }
            func rewardEdges() -> [CGFloat] {
                rewardLabels.compactMap { label in
                    allPopups(in: host).first { $0.accessibilityLabel() == label }.map { bounds($0).maxX }
                }
            }
            let boundEdges = rewardEdges()
            check(model.setShortcut(.spawnOlympian, chord: HotkeyChord(keyCode: 65502, modifiers: 0, keyLabel: "")) == .applied
               && model.setShortcut(.spawnSpecial, chord: HotkeyChord(keyCode: 65503, modifiers: 0, keyLabel: "")) == .applied,
                   "could not clear the remaining in-memory reward shortcuts")
            wait("rows with no visible shortcut still reserve badge space") {
                host.layoutSubtreeIfNeeded()
                let unboundEdges = rewardEdges()
                return unboundEdges.count == 3 && zip(unboundEdges, boundEdges).allSatisfy { $0 > $1 + 1.5 }
                    && (unboundEdges.max()! - unboundEdges.min()! <= 1.5)
            }
            model.resetShortcuts()
            localization.language = .en
        }

        if caseName.hasPrefix("observation-") || caseName.hasPrefix("reduced-") || caseName.hasPrefix("timing-") {
            checkObservationScope()
        } else if occupied {
            phase("nonowner affordances")
            observe(roomAllowsActions: true)
            check(!model.canEditIntent && !model.canMutate && !model.canMutateResources,
                  "non-owner is offered live and durable control despite the missing lease")
            let ownership = TrainerTextToken(key: "host.liveSession.occupied")
            check(model.intentUnavailableReason == ownership && model.disableAllUnavailableReason == ownership
                  && model.intentUnavailableReason
                      == model.backendStatus.admissionIssue(for: HadesCommand.setFeature, connected: model.connected),
                  "non-owner intent and Disable All did not use Core's admission")
            let ids = ["hades.gameSpeed", "shortcut.increaseGameSpeed", "numeric.damageMultiplier",
                       "shortcut.moneyMultiplierEnabled", "hades.minimumRarity", "hades.rarity.forceLegendary",
                       "hades.fishing.probability", "hades.chaosGate.probability", "hades.resources", "hades.health"]
            for language in TrainerPresentationLanguage.allCases {
                localization.language = language
                let reason = localization.string(ownership)
                check(reason != ownership.key, "missing localization for target ownership")
                for id in ids + traitMutations {
                    let row = result(id)
                    check(!row.isAvailable && row.unavailableReason == reason,
                          "\(id) did not explain blocked destination in \(language.rawValue)")
                }
                check(result("hades.catalog").isAvailable && result("hades.manage.diagnostics").isAvailable,
                      "lost browse/diagnostics access without ownership")
            }
            checkNativeReasons(occupied: true)
            let before = commands()
            let noticeBefore = feedback.count
            for shortcut in [HadesShortcutAction.increaseGameSpeed, .moneyMultiplierEnabled, .resourceMultiplierEnabled,
                             .boonRarityEnabled, .openSellTraits] {
                model.performShortcut(shortcut.rawValue)
                check(model.feedback?.text == ownership && model.feedback?.tone == .warning,
                      "\(shortcut) did not explain why it was rejected")
            }
            check(feedback.dropFirst(noticeBefore).allSatisfy { $0 == .rejected } && feedback.count == noticeBefore + 5,
                  "non-owner hotkey claimed success")
            var results: [Bool] = []
            model.setFeature(.gameSpeed, value: 1.5) { results.append($0) }
            model.setBoonRarity(target: "Epic", forceLegendary: false, forceDuo: false) { results.append($0) }
            model.setFishingChance(55) { results.append($0) }
            model.setChaosGateChance(55) { results.append($0) }
            model.setResource("Gems", value: 99)
            check(results == [false, false, false, false] && commands() == before && model.hostActionsEnabled,
                  "an unavailable edit was accepted")
            check(model.backendStatus.errorCode != "target_ownership_unavailable",
                  "unavailable edits tried transport instead of using presentation admission")
            model.runDiagnostics()
            wait("passive diagnostics still dispatched") { model.hostActionsEnabled && commands().count > before.count }
            check(commands().dropFirst(before.count) == ["observe_status"], "unavailable actions crossed to worker")
            model.applyBackendPayload(["connected": false, "pid": 77, "heroReady": false, "resourcesReady": false])
            check(!model.canEditIntent && !result("hades.gameSpeed").isAvailable,
                  "non-owner gained durable controls by clearing its connected observation")
        } else {
            phase("owner discovery and shortcuts")
            check(!model.connected && model.canEditIntent, "owner did not start with legitimate detached configuration")
            for language in TrainerPresentationLanguage.allCases {
                localization.language = language
                let row = result("shortcut.\(sell.rawValue)")
                check(!model.canOpenSellTraitsAction && !row.isAvailable && row.unavailableReason?.isEmpty == false,
                      "detached Sell Boons was discoverable but pretended to be available")
                let label = localization.string("host.search.revealInWorkbench", arguments: [row.title])
                check(label.contains(row.title) && !label.contains("{0}") && !label.contains("%@"),
                      "disabled navigation lost its action name in \(language.rawValue): \(label)")
                let detached = localization.string("hades.error.notConnected")
                for id in traitMutations {
                    let trait = result(id)
                    check(!trait.isAvailable && trait.canNavigate && trait.unavailableReason == detached,
                          "detached mutation \(id) did not explain the inactive trait destination")
                }
                check(result("hades.gameSpeed").isAvailable && result("hades.fishing.probability").isAvailable
                      && result("hades.minimumRarity").isAvailable && result("hades.catalog").isAvailable,
                      "detached durable controls or browse became unavailable")
            }
            let before = commands().count
            // Drive the production Arrow/Return + pointer selection coordinator
            // with the actual catalog. The Host uses the same eligibility
            // property and calls onNavigate before scrolling to this section.
            let sellQuery = localization.string(sell.key)
            let searchRows = { (query: String) in search.search(query, localization) }
            let id: (TrainerWorkbenchSearchCatalog.Result) -> String = { $0.id }
            let canNavigate: (TrainerWorkbenchSearchCatalog.Result) -> Bool = { $0.canNavigate }
            let sellID = "shortcut.\(sell.rawValue)"
            var navigatedTo: [String] = []
            let navigate = { (row: TrainerWorkbenchSearchCatalog.Result) in
                navigatedTo.append(row.sectionID)
                row.onNavigate()
            }
            var keyboard = TrainerWorkbenchSearchPresentation<String>()
            search.query.wrappedValue = sellQuery
            let rows = searchRows(sellQuery)
            let ids = rows.filter(canNavigate).map(id)
            keyboard.queryChanged(sellQuery, pageVisible: true, results: ids)
            if let sellIndex = ids.firstIndex(of: sellID) {
                for _ in 0..<sellIndex {
                    _ = keyboard.moveSelection(by: 1, query: sellQuery, pageVisible: true, results: ids)
                }
            }
            check(keyboard.selectedID == sellID && keyboard.submit(
                query: sellQuery, pageVisible: true, search: searchRows,
                identifier: id, isAvailable: canNavigate, navigate: navigate
            ), "Arrow/Return skipped the disabled but navigable Sell Boons result")
            check(search.query.wrappedValue.isEmpty && navigatedTo == [HadesWorkbenchSection.boons.id],
                  "Return did not reveal Boons without a mutation")
            search.query.wrappedValue = sellQuery
            keyboard.queryChanged(sellQuery, pageVisible: true, results: ids)
            check(keyboard.select(sellID, query: sellQuery, pageVisible: true, search: searchRows,
                                  identifier: id, isAvailable: canNavigate, navigate: navigate),
                  "direct selection could not reveal the disabled Sell Boons action")
            check(commands().count == before && feedback.isEmpty,
                  "navigating to an unavailable action dispatched or claimed a mutation")

            let defaultUnavailable = TrainerWorkbenchSearchCatalog.Result(
                id: "default", title: "Default", detail: "", icon: .controls, sectionID: "other",
                isAvailable: false, unavailableReason: "Disabled", onNavigate: { fatalError("non-navigable row opened") }
            )
            keyboard.queryChanged("default", pageVisible: true, results: [])
            check(!defaultUnavailable.canNavigate && !keyboard.submit(
                query: "default", pageVisible: true, search: { _ in [defaultUnavailable] },
                identifier: id, isAvailable: canNavigate, navigate: navigate
            ) && !keyboard.select(
                "default", query: "default", pageVisible: true, search: { _ in [defaultUnavailable] },
                identifier: id, isAvailable: canNavigate, navigate: navigate
            ), "other modules must explicitly opt in to unavailable navigation")
            model.performShortcut(HadesShortcutAction.increaseGameSpeed.rawValue)
            wait("legitimate detached speed write") { model.hostActionsEnabled && commands().count > before }
            check(commands().dropFirst(before) == ["set_feature"], "detached speed did not stay writable")
            // Only an observed hub identifies the reason. The same false
            // flag in a live chamber must not invent a screen/data failure.
            for (scene, key) in [("house", "hades.purgingPool.requiresChamber"),
                                 ("courtyard", "hades.purgingPool.requiresChamber"),
                                 ("run", "hades.purgingPool.unavailable")] {
                observe(roomAllowsActions: false, scene: scene)
                let reason = TrainerTextToken(key: key)
                let localized = localization.string(reason)
                check(localized != key && model.shortcutUnavailableReason(sell) == reason,
                      "Sell control gave an unverified reason in \(scene)")
                for id in ["shortcut.\(sell.rawValue)", "hades.purgingPool"] {
                    let row = result(id)
                    check(!row.isAvailable && row.canNavigate && row.unavailableReason == localized,
                          "\(id) did not explain the Sell control in \(scene)")
                }
                let count = commands().count
                model.performShortcut(sell.rawValue)
                check(commands().count == count && feedback.last == .rejected && model.feedback?.text == reason,
                      "Sell shortcut gave a different reason or crossed the backend in \(scene)")
            }
            for (action, key) in [(fish, "hades.fishing.unavailable.rod"), (chaos, "hades.chaosGate.unavailable.occupied")] {
                let row = result("shortcut.\(action.rawValue)")
                let reason = TrainerTextToken(key: key)
                check(!row.isAvailable && row.unavailableReason == localization.string(reason),
                      "search gave the wrong room reason for \(action)")
                let count = commands().count
                model.performShortcut(action.rawValue)
                check(commands().count == count && feedback.last == .rejected && model.feedback?.text == reason,
                      "wrong-room action claimed success or had a different explanation")
            }
            observe(roomAllowsActions: true)
            phase("owner native reasons and shortcut lanes")
            checkNativeReasons(occupied: false)
            checkNativeShortcutLanes()
            check(result("shortcut.\(sell.rawValue)").isAvailable && result("shortcut.\(fish.rawValue)").isAvailable
                  && result("shortcut.\(chaos.rawValue)").isAvailable, "an eligible room lost actions")
            check(result("hades.setLevel").unavailableReason == localization.string("hades.emptyTraits"),
                  "empty Current Effects advertised an editable level")
            model.applyBackendPayload([
                "connected": true, "pid": 77, "heroReady": false, "resourcesReady": true, "resources": ["Gems": 12],
            ])
            check(!result("hades.health").isAvailable && result("hades.resources").isAvailable,
                  "save-owned balances became unavailable when only the Hero retired")
            phase("owner native catalog and labels")
            checkNativeCatalogNames()

            _ = NSApplication.shared.setActivationPolicy(.prohibited)
            NSApp.finishLaunching()
            enableNativeAccessibility()
            model.applyBackendPayload([
                "catalog": [], "resourceCatalog": [],
                "traitNames": ["FixtureTrait": ["en": "An Unusually Long Boon Name", "zh-CN": "测试长名字祝福"]],
                "worldRewards": [[
                    "id": "FixtureReward", "kind": "consumable", "names": ["en": "Fixture Reward", "zh-CN": "测试奖励"],
                    "doorAllowed": true, "group": "pickup", "section": "pickup",
                ]],
            ])
            model.applyBackendPayload([
                "connected": true, "pid": 77, "heroReady": true, "resourcesReady": true, "scene": "run",
                "target": ["heroId": "run:hero:1"], "resources": ["Gems": 12],
                "traits": [["instanceId": "fixture-trait", "name": "FixtureTrait", "rarity": "Common",
                            "level": 2, "canEdit": true, "canRemove": true, "limitation": ""]],
                "world": [
                    "roomId": "room:1", "objects": [], "canFish": false, "canChaos": false,
                    "doors": [["id": "fixture:door", "number": 1, "roomKind": "combat", "reward": "FixtureReward",
                               "targets": [["id": "combat", "kind": "roomCategory", "acceptsReward": true],
                                           ["id": "FixtureReward", "kind": "reward"]]]],
                ] as [String: Any],
            ])
            model.rooms.selectedWorldExitTarget = "combat>FixtureReward"
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 2400),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: HadesView(model: model).frame(width: 760)
                .environmentObject(localization).trainerTheme(.standard))
            window.contentView = host
            defer { window.close() }
            func popup(_ view: NSView, id: String) -> NSPopUpButton? {
                if let button = view as? NSPopUpButton, button.accessibilityIdentifier() == id { return button }
                return view.subviews.lazy.compactMap { popup($0, id: id) }.first
            }
            func textField(_ view: NSView, id: String) -> NSTextField? {
                if let field = view as? NSTextField, field.accessibilityIdentifier() == id { return field }
                return view.subviews.lazy.compactMap { textField($0, id: id) }.first
            }
            func checkMuted(_ title: NSAttributedString?, primary: String, metadata: String) {
                guard let title, title.string == primary + " · " + metadata else {
                    fatalError("wrong door/target title: \(title?.string ?? "(missing)")")
                }
                let start = primary.utf16.count
                check(title.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor != .secondaryLabelColor,
                      "door/target primary title should remain prominent")
                check((start..<title.length).allSatisfy {
                    title.attribute(.foregroundColor, at: $0, effectiveRange: nil) as? NSColor == .secondaryLabelColor
                }, "door/target secondary text was not muted")
            }
            let beforeLabels = commands()
            var editableHeightByLanguage: [TrainerPresentationLanguage: CGFloat] = [:]
            for language in [TrainerPresentationLanguage.en, .zhCN] {
                localization.language = language
                let doorTitle = localization.string("hades.worldActions.exitNumber", arguments: ["1"])
                let room = localization.string("hades.worldActions.route.combat")
                let reward = language == .en ? "Fixture Reward" : "测试奖励"
                let name = language == .en ? "An Unusually Long Boon Name" : "测试长名字祝福"
                let removeTitle = localization.string("hades.removeAllMatching", arguments: [name])
                wait("localized door metadata and remove label") {
                    host.layoutSubtreeIfNeeded()
                    return popup(host, id: "hades.worldActions.currentExit")?.accessibilityValue() as? String == doorTitle + " · " + room + " · " + reward
                        && nativeAccessibilityControls(host).contains {
                            $0.identifier == "hades.currentTrait.remove" && $0.role == "AXButton" && $0.label == removeTitle && $0.enabled
                        }
                }
                editableHeightByLanguage[language] = host.fittingSize.height
                let door = popup(host, id: "hades.worldActions.currentExit")!
                let target = popup(host, id: "hades.worldActions.target")!
                let selectedDoor = door.menu?.items.first { $0.representedObject as? String == "fixture:door" }
                checkMuted(selectedDoor?.attributedTitle, primary: doorTitle, metadata: room + " · " + reward)
                checkMuted((door.cell as? NSPopUpButtonCell)?.menuItem?.attributedTitle,
                           primary: doorTitle, metadata: room + " · " + reward)
                checkMuted((target.cell as? NSPopUpButtonCell)?.menuItem?.attributedTitle, primary: room, metadata: reward)
                let remove = nativeAccessibilityControls(host).first { $0.identifier == "hades.currentTrait.remove" }!
                let available = window.convertToScreen(host.convert(host.bounds, to: nil)).insetBy(dx: -1, dy: -1)
                check(remove.frame.width > 0 && remove.frame.minX >= available.minX && remove.frame.maxX <= available.maxX,
                      "Remove spills outside the 760-point workbench: \(remove.frame)")
            }
            // Limited trait routes explanation to control tooltips (no inline caption / height shift),
            // and an active world exit lease displays Undo rather than Cancel.
            model.applyBackendPayload([
                "connected": true, "pid": 77, "heroReady": true, "resourcesReady": true, "scene": "run",
                "target": ["heroId": "run:hero:1"], "resources": ["Gems": 12],
                "traits": [["instanceId": "fixture-trait", "name": "FixtureTrait", "rarity": "Common",
                            "level": 2, "canEdit": false, "canRemove": false, "limitation": "duplicateName"]],
                "world": [
                    "roomId": "room:1", "objects": [], "canFish": false, "canChaos": false,
                    "doors": [[
                        "id": "fixture:door", "number": 1, "roomKind": "combat", "reward": "FixtureReward",
                        "targets": [["id": "combat", "kind": "roomCategory", "acceptsReward": true],
                                    ["id": "FixtureReward", "kind": "reward"]],
                        "activeLease": ["room": "combat", "reward": "FixtureReward", "leaseToken": "fixture-lease"],
                    ]],
                ] as [String: Any],
            ])
            let limitationText = localization.string("hades.limitation.duplicateName")
            let undoLabel = localization.string("hades.worldActions.undo")
            wait("limited trait and active door Undo did not update") {
                host.layoutSubtreeIfNeeded()
                let controls = nativeAccessibilityControls(host)
                return controls.contains { $0.identifier == "hades.currentTrait.remove" && !$0.enabled }
                    && controls.contains { $0.identifier == "hades.worldActions.apply" && $0.label == undoLabel }
            }
            check(abs(host.fittingSize.height - (editableHeightByLanguage[.zhCN] ?? 0)) <= 1,
                  "limited trait shifted HadesView height")
            let controlsAfterLimit = nativeAccessibilityControls(host)
            check(!controlsAfterLimit.contains { $0.role == "AXStaticText" && $0.text == limitationText },
                  "limited trait rendered an inline AXStaticText limitation caption")
            check(textField(host, id: "hades.currentTrait.level")?.isEnabled == false
                  && textField(host, id: "hades.currentTrait.level")?.accessibilityHelp() == limitationText,
                  "disabled level field did not expose Hades trait limitation help")
            check(popup(host, id: "hades.currentTrait.rarity")?.isEnabled == false
                  && popup(host, id: "hades.currentTrait.rarity")?.accessibilityHelp() == limitationText,
                  "disabled rarity popup did not expose Hades trait limitation help")
            check(controlsAfterLimit.first { $0.role == "AXButton" && $0.label == localization.string("hades.setLevel") }?.help == limitationText,
                  "disabled Set Level button did not expose Hades trait limitation help")
            check(controlsAfterLimit.first { $0.role == "AXButton" && $0.label == localization.string("hades.setRarity") }?.help == limitationText,
                  "disabled Set Rarity button did not expose Hades trait limitation help")
            check(controlsAfterLimit.first { $0.identifier == "hades.currentTrait.remove" }?.help == limitationText,
                  "disabled Remove button did not expose Hades trait limitation help")

            model.applyBackendPayload([
                "connected": true, "pid": 77, "heroReady": true, "resourcesReady": true, "scene": "run",
                "target": ["heroId": "run:hero:1"], "resources": ["Gems": 12],
                "traits": [["instanceId": "fixture-trait-1", "name": "FixtureTrait", "rarity": "Common",
                            "level": 1, "canEdit": true, "canRemove": true, "limitation": ""]],
                "world": [
                    "roomId": "room:1", "objects": [], "canFish": false, "canChaos": false,
                    "doors": [["id": "fixture:door", "number": 1, "roomKind": "combat", "reward": "FixtureReward",
                               "targets": [["id": "combat", "kind": "roomCategory", "acceptsReward": true],
                                           ["id": "FixtureReward", "kind": "reward"]]]],
                ] as [String: Any],
            ])
            wait("level:1 editable trait did not enable Remove") {
                host.layoutSubtreeIfNeeded()
                return nativeAccessibilityControls(host).contains {
                    $0.identifier == "hades.currentTrait.remove" && $0.enabled && $0.label == localization.string("hades.remove")
                }
            }
            let singleLineTraitHeight = host.fittingSize.height
            model.applyBackendPayload(["connected": false, "pid": 77, "heroReady": false, "resourcesReady": false])
            wait("placeholder Remove remains mounted and disabled") {
                host.layoutSubtreeIfNeeded()
                return nativeAccessibilityControls(host).contains {
                    $0.identifier == "hades.currentTrait.remove" && !$0.enabled
                }
            }
            check(abs(host.fittingSize.height - singleLineTraitHeight) <= 1,
                  "empty vs single-line trait changed HadesCurrentTraitControls height")
            check(commands() == beforeLabels, "rendering door labels and Remove dispatched a runtime action")
        }
        phase("worker shutdown")
        session.stop()
        wait("fixture worker stopped") { !model.backendAvailable && !model.busy }
        let unavailable = TrainerTextToken(key: "host.backend.error.unavailable")
        check(model.intentUnavailableReason == unavailable && model.disableAllUnavailableReason == unavailable,
              "backend unavailability did not replace the previous admission reason")
        check(!result("hades.gameSpeed").isAvailable
              && result("hades.gameSpeed").unavailableReason == localization.string(unavailable),
              "search did not explain the unavailable backend")
        print("hades_workbench_availability_ok")
    }
}
'''

OBSERVATION_VIEWS = {
    "HadesView": "HadesView.swift",
    "HadesValuesSection": "Views/HadesValuesSection.swift",
    "HadesCommonControlsSection": "Views/HadesCommonControlsSection.swift",
    "HadesBoonsSection": "Views/HadesBoonsSection.swift",
    "HadesResourcesSection": "Views/HadesResourcesSection.swift",
    "HadesRoomsPanel": "Views/HadesRoomsPanel.swift",
    "HadesManagementSection": "Views/HadesManagementSection.swift",
}


def instrument_observation(root):
    marker = "    var body: some View {\n"
    patched = {}
    for name, relative in OBSERVATION_VIEWS.items():
        path = ROOT / "Modules/hades/frontend" / relative
        text = path.read_text(encoding="utf-8")
        section = text.index(f"struct {name}: View {{")
        body = text.index(marker, section) + len(marker)
        patched[path] = root / path.name
        observed = text[:body] + f'        let _ = HadesSectionProbe.record("{name}")\n' + text[body:]
        if name == "HadesBoonsSection":
            enabled = "enabled: reason == nil,"
            assert observed.count(enabled) == 1
            observed = observed.replace(enabled, "enabled: HadesSectionProbe.sell(reason == nil),")
        if name == "HadesCommonControlsSection":
            # Common's lazy ForEach evaluates the row without necessarily
            # re-evaluating the enclosing section body.
            feature_state = "        model.featurePresentation(feature).trainerControlState(using: theme, localization: localization)"
            assert observed.count(feature_state) == 1
            observed = observed.replace(
                feature_state,
                '        if feature == .invincibility { HadesSectionProbe.record("HadesCommonInvincibilityRow"); HadesSectionProbe.switchStates.append(model.settings.isEnabled(feature) && model.canEditIntent) }\n'
                '        return model.featurePresentation(feature).trainerControlState(using: theme, localization: localization)',
            )
        patched[path].write_text(observed, encoding="utf-8")
    probe = root / "HadesSectionProbe.swift"
    probe.write_text("""@MainActor package enum HadesSectionProbe {
    package static var counts: [String: Int] = [:]
    package static var sellStates: [Bool] = []
    package static var switchStates: [Bool] = []
    package static func record(_ name: String) { counts[name, default: 0] += 1 }
    package static func sell(_ enabled: Bool) -> Bool {
        sellStates.append(enabled)
        return enabled
    }
}
""", encoding="utf-8")
    sidebar = ROOT / "Sources/Core/Host/TrainerHost.swift"
    text = sidebar.read_text(encoding="utf-8")
    start = text.index("struct TrainerHostSidebarSections")
    body = text.index(marker, start) + len(marker)
    text = text[:body] + "        let _ = HadesSidebarProbe.recordSections()\n" + text[body:]
    body = text.index(marker, text.index("struct TrainerHostView<")) + len(marker)
    text = text[:body] + "        let _ = HadesSidebarProbe.recordPage()\n" + text[body:]
    call = "        TrainerSidebarCard(\n"
    assert text.count(call) == 1
    patched[sidebar] = root / sidebar.name
    patched[sidebar].write_text(text.replace(
        call, "        let _ = HadesSidebarProbe.recordBusy(pause?.active == true)\n" + call
    ), encoding="utf-8")
    # Exercise the system preference path without changing the runner's settings.
    buttons = ROOT / "Sources/Core/UI/Components/TrainerListControls.swift"
    patched[buttons] = root / buttons.name
    sidebar_card = ROOT / "Sources/Core/UI/TrainerSidebar.swift"
    patched[sidebar_card] = root / sidebar_card.name
    for path in (sidebar_card, buttons):
        content = path.read_text(encoding="utf-8")
        if path == buttons:
            # One mounted workbench, same eligibility projection. Compare
            # native disable, a separate text-only AX button, and the leaf.
            start = content.index(marker, content.index("struct TrainerActionButton<")) + len(marker)
            end = content.index("\n    }\n}", start)
            content = content[:start] + """        let admitted = enabled && pause?.active != true
        let mode = HadesSidebarProbe.buttonStyle(title, admitted: admitted, scoped: pause != nil)
        if mode == "plain" {
            Button(role: role, action: action, label: label).disabled(!admitted)
        } else if mode == "mirror" {
            Button(role: role, action: perform, label: label)
                .disabled(!enabled)
                .allowsHitTesting(admitted)
                .accessibilityRepresentation {
                    Button(role: role, action: perform) { Text(verbatim: title) }
                        .buttonStyle(.plain).disabled(!admitted)
                }
        } else {
""" + content[start:end] + '\n        }' + content[end:]
        setting = r"@Environment(\.accessibilityReduceMotion) private var reduceMotion"
        assert setting in content
        patched[path].write_text(content.replace(
            setting, setting.replace("var reduceMotion", "var systemReduceMotion")
            + '\n    private var reduceMotion: Bool { CommandLine.arguments.last?.hasPrefix("reduced-") == true || systemReduceMotion }'
        ), encoding="utf-8")
    sidebar_probe = root / "HadesSidebarProbe.swift"
    sidebar_probe.write_text("""import Observation
@MainActor @Observable package final class HadesTimingStyle {
    package var mode = "leaf"
}
@MainActor package enum HadesSidebarProbe {
    package static let style = HadesTimingStyle()
    package static var renderedStyle = ""
    package static var sellTitle = ""
    package static var sellAdmitted: Bool?
    static func buttonStyle(_ title: String, admitted: Bool, scoped: Bool) -> String {
        let mode = style.mode
        if scoped && title == sellTitle {
            renderedStyle = mode
            sellAdmitted = admitted
        }
        return mode
    }
    package static var sectionPasses = 0
    package static var pagePasses = 0
    package static var deferred = false
    package static func recordSections() { sectionPasses += 1 }
    package static func recordPage() { pagePasses += 1 }
    package static func recordBusy(_ value: Bool) { deferred = value }
}
""", encoding="utf-8")
    return patched, {"Hades": [probe], "TrainerCore": [sidebar_probe]}


with tempfile.TemporaryDirectory(prefix="mgt-hades-workbench-") as directory:
    root = Path(directory)
    source = root / "main.swift"
    source.write_text(HARNESS, encoding="utf-8")
    for language in ("en", "zh-CN"):
        destination = root / f"{language}.lproj"
        destination.mkdir()
        shutil.copy2(ROOT / "Resources/Localization" / f"{language}.lproj" / "Host.strings", destination / "Host.strings")
    binary = root / "fixture"
    patched, instrumentation = instrument_observation(root)
    build_offline_fixture("hades_workbench_availability", games=("hades",), patched=patched,
                          instrumentation=instrumentation, harness_sources=[
        ROOT / "tests/fixtures/swift/TrainerBackendFixture.swift",
        ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
        ROOT / "tests/fixtures/swift/NativeAccessibility.swift",
        ROOT / "tests/fixtures/swift/SettingEditPaint.swift",
        source,
    ], output=binary, cwd=ROOT)
    failures = []
    # Native paints in either connection state can take substantially longer
    # on CI. Keep each held edit through its reply in the same window, but
    # give each connection state its own watchdog, even with Reduce Motion.
    cases = (
        ("timing-invincibility", "timing-damageMultiplier", "timing-gameSpeed")
        if compare_edit_timing else
        ("owner", "nonowner", "observation-offline", "observation-toggle",
         "observation-rarity", "observation-values", "reduced-offline", "reduced-toggle",
         "reduced-rarity", "reduced-values")
    )
    for case in cases:
        folder = root / case
        folder.mkdir()
        worker = folder / "worker.py"
        worker.write_text(WORKER.replace("HOST_VERSION", str(HOST_PROTOCOL_VERSION)).replace("MODULE_VERSION", str(MODULE_VERSION)),
                          encoding="utf-8")
        home = folder / "home"
        home.mkdir()
        tmp = folder / "tmp"
        tmp.mkdir()
        result = launch_fixture(
            [str(binary), str(worker), FixtureWorker(sys.executable), case],
            journey="hades.workbench_availability", budgets=JOURNEY_BUDGETS,
            native_completion=NATIVE_NUMERIC_COVERAGE[1],
            phase_file=folder / "native-phase.txt",
            diagnostics=(folder / "worker.commands.jsonl", folder / "worker.log",
                         folder / "observation.commands.jsonl", folder / "observation.log"),
            capture_output=True, text=True,
            env={**os.environ, "HOME": str(home), "CFFIXED_USER_HOME": str(home), "TMPDIR": str(tmp)},
        )
        print(case, result.stdout, result.stderr, sep="\n")
        if result.returncode or "hades_workbench_availability_ok" not in result.stdout.splitlines():
            failures.append(case)
    if failures:
        raise SystemExit("Failed cases: " + ", ".join(failures))
