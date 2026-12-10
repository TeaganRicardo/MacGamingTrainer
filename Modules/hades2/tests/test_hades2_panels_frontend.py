"""Consolidated macOS frontend suites for Hades II Chaos Gate, Force Enable Rerolls, and Gathering/Garden panels."""

MGT_PLATFORM = "macos"

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tests"))
from hades2_panels_journey_budgets import JOURNEY_BUDGETS
from macos_fixture_policy import FixtureWorker, launch_fixture
from swift_test_compiler import SWIFT_CORE_MODULE, compile_swift_test
import json
import os
import shutil
import tempfile

if sys.platform != "darwin":
    raise SystemExit("macOS-only Hades II panels model/view seam")

ROOT = Path(__file__).resolve().parents[3]
PYTHON, SWIFTC = shutil.which("python3"), shutil.which("swiftc")
if not PYTHON or not SWIFTC:
    raise SystemExit("python3/swiftc required for Hades II panels tests")

MODULE_PROTOCOL = str(json.loads((ROOT / "Modules/hades2/module.json").read_text(encoding="utf-8"))["protocolVersion"])

CHAOS_GATE_WORKER = r'''
import argparse, json, pathlib, sys
p = argparse.ArgumentParser(); p.add_argument('--game', required=True)
args, _ = p.parse_known_args()
probability = None
trace = pathlib.Path(__file__).with_suffix('.trace')
for line in sys.stdin:
 req = json.loads(line)
 with trace.open('a') as out: out.write(json.dumps(req) + '\n')
 if req['command'] == 'set_chaos_gate_desired':
  assert set(req['params']) == {'probability'}
  probability = req['params']['probability']
 state = {'connected': True, 'status': 'ready', 'scene': 'run',
          'chaosGateProbability': probability, 'gatheringProbabilities': {'mining': 25},
          'chaosGateTarget': {'available': True, 'scopeToken': 'observed-chaos'}}
 if req['command'] == 'generate_chaos_gate':
  assert req['params'] == {'scopeToken': 'observed-chaos'}
 if req['command'] == 'status': state.pop('chaosGateProbability')
 if req['command'] == 'reset_desired': probability = None; state['chaosGateProbability'] = None
 print(json.dumps({'type': 'result', 'id': req['id'], 'protocolVersion': 6, 'moduleProtocolVersion': __MGT_MODULE_PROTOCOL__,
                   'gameID': args.game, 'ok': True, 'result': state}), flush=True)
'''.replace("__MGT_MODULE_PROTOCOL__", MODULE_PROTOCOL)

FORCE_REROLLS_WORKER = r'''
import argparse, json, pathlib, sys
p = argparse.ArgumentParser(); p.add_argument('--game', required=True)
args, _ = p.parse_known_args()
enabled = False
trace = pathlib.Path(__file__).with_suffix('.trace')
for raw in sys.stdin:
    req = json.loads(raw)
    with trace.open('a') as out:
        out.write(json.dumps(req) + '\n')
    if req['command'] == 'set_desired':
        assert req['params'] == {'feature': 'forceEnableRerolls', 'value': (not enabled)}
        enabled = not enabled
    state = {
        'connected': True,
        'status': 'ready',
        'scene': 'run',
        'capabilities': {'setFeature': True},
        'desiredFeatures': {'forceEnableRerolls': enabled},
        'activeFeatures': {'forceEnableRerolls': enabled},
        'featureSupport': {'forceEnableRerolls': True},
        'rerolls': 10,
    }
    reply = {
        'type': 'result',
        'id': req['id'],
        'protocolVersion': 6,
        'moduleProtocolVersion': __MGT_MODULE_PROTOCOL__,
        'gameID': args.game,
        'ok': True,
        'result': state,
    }
    print(json.dumps(reply), flush=True)
'''.replace("__MGT_MODULE_PROTOCOL__", MODULE_PROTOCOL)

GATHERING_WORKER = r'''
import argparse, json, pathlib, sys, time
p = argparse.ArgumentParser(); p.add_argument('--game', required=True)
args, _ = p.parse_known_args()
probabilities = {}
generated = None
garden_matured = False
trace = pathlib.Path(__file__).with_suffix('.trace')
offline = pathlib.Path(__file__).stem == "offline-preferences"
offline_scans = 0
for raw in sys.stdin:
 req = json.loads(raw)
 with trace.open('a') as out: out.write(json.dumps(req) + '\n')
 state = {'connected': True, 'status': 'ready', 'scene': 'run',
          'capabilities': {'matureGarden': not garden_matured}, 'gatheringProbabilities': probabilities,
          'gardenScopeToken': None if garden_matured else 'observed-garden',
          'gatheringTargets': {name: {'available': True, 'scopeToken': 'observed-' + name} for name in ('flora', 'mining', 'digging', 'shades', 'fishing')}}
 if req['command'] == 'mature_garden':
  assert req['params'] == {'scopeToken': 'observed-garden'}
  garden_matured = True
  state['capabilities']['matureGarden'] = False
  state['gardenScopeToken'] = None
  state['lastAction'] = {'requestId': req['id'], 'command': 'mature_garden', 'outcome': 'completed'}
 elif req['command'] == 'set_gathering_desired':
  family, value = req['params']['family'], req['params']['probability']
  if value is None: probabilities.pop(family, None)
  else: probabilities[family] = value
 elif req['command'] == 'generate_gathering':
  family = req['params']['family']
  assert family in ('flora', 'mining') and req['params']['scopeToken'] == 'observed-' + family
  if family == 'flora':
   generated = req['id']
   state['gatheringTargets']['flora'] = {'available': False, 'reason': 'hades2.gathering.unavailable.existing'}
  state['lastAction'] = {'requestId': req['id'], 'command': 'generate_gathering', 'outcome': 'completed'}
 elif req['command'] == 'status' and generated:
  state['status'] = 'restart_required'
  state['gatheringTargets'] = {}
  state['lastAction'] = {'requestId': generated, 'command': 'generate_gathering', 'outcome': 'outcome_unknown'}
 if offline:
  if req['command'] == 'scan':
   offline_scans += 1
   state = {'connected': False, 'status': 'disconnected'}
   if offline_scans == 1: state['chaosGateProbability'] = 35
   else:
    state.update(pid=6161, warning='verified detached snapshot',
                 resources=[{'id': 'MetaCurrency', 'name': 'Ashes', 'locked': True, 'count': 52},
                            {'id': 'Ore', 'name': 'Ore', 'locked': False, 'count': None}],
                 elements=[{'id': 'Fire', 'name': 'Fire', 'locked': True, 'count': 10},
                           {'id': 'Water', 'name': 'Water', 'locked': False, 'count': None}])
  elif req['command'] == 'core.save.apply_staged':
   state = {'operation': {'applied': False}}
  else:
   release = pathlib.Path(__file__).with_suffix('.release')
   deadline = time.monotonic() + 5
   while not release.exists() and time.monotonic() < deadline:
    time.sleep(0.005)
   state = {'status': 'not_running', 'health': 999, 'gardenScopeToken': 'expired-garden'}
   if req['command'] == 'set_gathering_desired':
    state['gatheringProbabilities'] = probabilities
   elif req['command'] == 'set_chaos_gate_desired':
    state['chaosGateProbability'] = req['params']['probability']
   elif req['command'] == 'load_profile':
    state['desiredLocks'] = {'stats': {'grasp': 30}, 'vitals': {'health': {'current': 60, 'max': 100}},
                             'resources': {'Money': 41, 'MetaCurrency': 52}, 'elements': {'Fire': 10},
                             'rerolls': 3, 'biomeTime': True}
    state.update(healthLocked=True, moneyLocked=True, money=41, rerollsLocked=True, rerolls=3,
                 biomeTimeLocked=True, biomeTime=700, stats={'grasp': {'locked': True, 'target': 30, 'value': 999},
                                                          'dodge': {'locked': False, 'value': 999}},
                 resources=[{'id': 'MetaCurrency', 'name': 'Ashes', 'locked': True, 'count': 52},
                            {'id': 'Ore', 'name': 'Ore', 'locked': False, 'count': 999}],
                 elements=[{'id': 'Fire', 'name': 'Fire', 'locked': True, 'count': 10},
                           {'id': 'Water', 'name': 'Water', 'locked': False, 'count': 999}])
   elif req['command'] == 'diagnostics':
    state = {'checks': [{'name': 'Worker verified', 'ok': True, 'detail': 'fixture'}], 'passed': 1, 'total': 1}
 reply = {'type': 'result', 'id': req['id'], 'protocolVersion': 6, 'moduleProtocolVersion': __MGT_MODULE_PROTOCOL__, 'gameID': args.game, 'ok': True, 'result': state}
 if offline:
  if req['command'] in ('scan', 'diagnostics'):
   reply['targetScope'] = {'kind': 'process', 'pid': state['pid']} if 'pid' in state else {'kind': 'observation'}
  else:
   reply['targetScope'] = {'kind': 'process', 'pid': None}  # Prior unverified projection.
 print(json.dumps(reply), flush=True)
'''.replace("__MGT_MODULE_PROTOCOL__", MODULE_PROTOCOL)

CHAOS_GATE_SWIFT = r'''
import AppKit
import Foundation
import Hades2
import SwiftUI
import __CORE_MODULE__

private func check(_ value: @autoclosure () -> Bool, _ message: String) { if !value() { fatalError(message) } }
private func pump() { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
private func wait(_ predicate: () -> Bool) {
    let deadline = Date().addingTimeInterval(4)
    while !predicate(), Date() < deadline { pump() }
    check(predicate(), "worker/model did not reach expected state")
}

@MainActor
func verifyPairedOccurrence<Panel: View>(
    _ panel: Panel, worker: URL, localization: TrainerLocalizationStore,
    fieldLabel: String, generateLabel: String, editCommand: String, generateCommand: String,
    idle: () -> Bool
) {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    app.finishLaunching()
    let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 1000, height: 440),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: panel.environmentObject(localization)
        .trainerTheme(.standard).trainerDismissTextEditingOnClickAway())
    window.contentView = host
    defer { window.close() }
    window.orderBack(nil)
    window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
    enableNativeAccessibility()

    func inputField(_ view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.accessibilityLabel() == fieldLabel { return field }
        return view.subviews.lazy.compactMap(inputField).first
    }
    func generateButton() -> NativeAccessibilityControl? {
        host.layoutSubtreeIfNeeded()
        return namedNativeControl(host, role: "AXButton", name: generateLabel)
    }
    wait { generateButton()?.enabled == true && inputField(host)?.isEnabled == true }
    let input = inputField(host)!
    var eventNumber = 0
    func click(releaseOutside: Bool = false) {
        guard let control = generateButton(), control.enabled, !control.frame.isEmpty else {
            fatalError("Generate missing from native panel")
        }
        eventNumber += 1
        let start = window.convertPoint(fromScreen: NSPoint(x: control.frame.midX, y: control.frame.midY))
        let now = ProcessInfo.processInfo.systemUptime
        func send(_ type: NSEvent.EventType, _ point: CGPoint) {
            app.sendEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: now,
                windowNumber: window.windowNumber, context: nil, eventNumber: eventNumber, clickCount: 1, pressure: 1)!)
        }
        send(.leftMouseDown, start)
        let end = releaseOutside ? NSPoint(x: 2, y: 2) : start
        if releaseOutside { send(.leftMouseDragged, end) }
        send(.leftMouseUp, end)
        pump()
    }
    func fieldEditor() -> NSTextView {
        if input.currentEditor() == nil {
            check(window.makeFirstResponder(input), "could not focus probability input")
        }
        return input.currentEditor() as! NSTextView
    }
    func enter(_ value: String) {
        let editor = fieldEditor()
        editor.insertText(value, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
        check(editor.string == value, "native probability field did not retain input")
        pump()
    }
    let trace = worker.deletingPathExtension().appendingPathExtension("trace")
    func wire() -> [[String: Any]] {
        let logged = (try? String(contentsOf: trace, encoding: .utf8)) ?? ""
        return logged.split(separator: "\n").compactMap {
            try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }
    }
    let before = wire().count
    enter("101")
    click()
    check(input.accessibilityHelp() == localization.string("hades2.input.invalid"),
          "invalid paired edit did not report validation")
    check(wire().count == before && idle(), "invalid probability still generated")

    enter("27")
    click(releaseOutside: true)
    check(wire().count == before && idle() && input.currentEditor()?.string == "27",
          "pointer release outside the paired action committed or generated")
    let editor = fieldEditor()
    editor.setMarkedText("28", selectedRange: NSRange(location: 2, length: 0),
                         replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
    check(editor.hasMarkedText(), "fixture could not mark probability composition")
    click()
    check(wire().count == before && idle() && editor.hasMarkedText(),
          "Generate committed or interrupted marked probability text")
    editor.unmarkText()

    enter("26")
    click()
    wait { idle() && wire().count == before + 2 }
    let commands = Array(wire().dropFirst(before))
    check(commands.compactMap { $0["command"] as? String } == [editCommand, generateCommand],
          "one native click did not edit then generate exactly once")
    check((commands[0]["params"] as? [String: Any])?["probability"] as? Double == 26,
          "Generate used the wrong probability draft")
}

enum ChaosGateJourney {
    @MainActor static func run(_ args: [String]) throws {
        let python = URL(fileURLWithPath: args[1])
        let worker = URL(fileURLWithPath: args[2])
        let temp = worker.deletingLastPathComponent()
        let session = TrainerBackendSession(client: BackendClient(process: BackendProcess(executableURL: python, argumentsPrefix: ["-u"])))
        let model = makeFixtureModel(Hades2GameModule.self, session: session,
            logSink: TrainerLogSink(url: temp.appendingPathComponent("log")),
            backendScriptURL: worker) {
            Hades2TrainerModel(services: $0, runLogDirectoryURL: temp.appendingPathComponent("no-game-log"),
                shortcutDefaults: InMemoryDefaults())
        }

        wait { model.backendAvailable && !model.busy && model.protocolCompatible }
        check(model.chaosGateProbability == nil, "default is not Native")
        let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
        localization.registerModulePresentation(prefix: Hades2GameModule.presentationKeyPrefix) {
            Hades2GameModule.presentationText(key: $0, arguments: $1, language: $2)
        }
        let host = NSHostingView(rootView: Hades2GameModule.makeContent(model: model).environmentObject(localization))
        host.frame = NSRect(x: 0, y: 0, width: 1100, height: 2400); host.layoutSubtreeIfNeeded()

        let generation = model.editGeneration
        check(model.completeTextEdit(.chaosGate, text: "", changed: false, generation: generation).isEmpty,
              "Native did not remain an empty optional value after focus/blur")
        model.setChaosGateProbability(0)
        wait { !model.busy && model.chaosGateProbability == 0 }
        model.setChaosGateProbability(25.5)
        wait { !model.busy && model.chaosGateProbability == 25.5 }
        model.setChaosGateProbability(100)
        wait { !model.busy && model.chaosGateProbability == 100 }
        for invalid in [101.0, -1.0, .nan, .infinity] { model.setChaosGateProbability(invalid) }
        for invalid in ["101", "-1", "nan", "inf", ""] {
            check(model.completeTextEdit(.chaosGate, text: invalid, generation: generation) == "100",
                  "invalid edit did not restore the previous explicit override")
        }
        model.refreshFromHost(); wait { !model.busy }
        check(model.chaosGateProbability == 100, "sparse status erased accepted setting")
        check(model.gatheringProbabilities[.mining] == 25, "Chaos setting erased Gathering state")
        check(localization.string("hades2.chaosGate.title") == "混沌之门", "HealthGate Chinese identity drift")
        localization.language = .en
        check(localization.string("hades2.chaosGate.title") == "Chaos Gate", "HealthGate English identity drift")
        let explanation = localization.string("hades2.chaosGate.explanation")
        check(explanation.contains("newly created") && explanation.contains("0%") && explanation.contains("100%"), "conditional/future-room bounds missing")
        model.setChaosGateProbability(nil)
        wait { !model.busy && model.chaosGateProbability == nil }
        let trace = try String(contentsOf: worker.deletingPathExtension().appendingPathExtension("trace"), encoding: .utf8)
        let requests = trace.split(separator: "\n").map { try! JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any] }
        let sets = requests.filter { $0["command"] as? String == "set_chaos_gate_desired" }
        check(sets.count == 4 && (sets.last?["params"] as? [String: Any])?["probability"] is NSNull, "invalid edit sent or Native restore omitted explicit null")
        check(requests.filter { $0["command"] as? String == "status" }.count == 1, "setting automatically polled")
        check(!requests.contains { $0["command"] as? String == "generate_gathering" }, "setting fabricated a generation intent")
        check(!Hades2StatePatch([:]).chaosGateProbability.isPresent, "absent field became null")
        check(Hades2StatePatch(["chaosGateProbability": NSNull()]).chaosGateProbability.isPresent, "explicit null became absent")
        for invalid: Any in [true, -1, 101, Double.nan, Double.infinity, "25"] {
            check(Hades2StatePatch(["chaosGateProbability": invalid]).chaosGateProbability.value == nil, "invalid probability decoded")
        }
        verifyPairedOccurrence(Hades2ChaosGatePanel(model: model), worker: worker, localization: localization,
            fieldLabel: localization.string("hades2.chaosGate.probability") + " " + localization.string("hades2.gathering.percent"),
            generateLabel: localization.string("hades2.chaosGate.probability") + " " + localization.string("hades2.chaosGate.generate"),
            editCommand: "set_chaos_gate_desired", generateCommand: "generate_chaos_gate",
            idle: { !model.busy && model.canAcceptRuntimeAction })
        session.stop(suppressTerminationError: true)
        print("hades2_chaos_gate_frontend_ok")
    }
}
'''.replace("__CORE_MODULE__", SWIFT_CORE_MODULE)

FORCE_REROLLS_SWIFT = r'''
import AppKit
import Foundation
import Hades2
import SwiftUI
import __CORE_MODULE__

private func check(_ value: @autoclosure () -> Bool, _ message: String) {
    if !value() { fatalError(message) }
}
private func pump(_ time: TimeInterval) {
    RunLoop.current.run(until: Date().addingTimeInterval(time))
}
private func wait(_ predicate: () -> Bool) {
    let deadline = Date().addingTimeInterval(4)
    while !predicate(), Date() < deadline { pump(0.02) }
    check(predicate(), "worker/model did not reach expected state")
}

enum ForceEnableRerollsJourney {
    @MainActor static func run(_ args: [String]) throws {
        let python = URL(fileURLWithPath: args[1])
        let worker = URL(fileURLWithPath: args[2])
        let temporary = worker.deletingLastPathComponent()
        let session = TrainerBackendSession(
            client: BackendClient(
                process: BackendProcess(executableURL: python, argumentsPrefix: ["-u"])
            )
        )
        let model = makeFixtureModel(Hades2GameModule.self, session: session,
            logSink: TrainerLogSink(url: temporary.appendingPathComponent("log")),
            backendScriptURL: worker) {
            Hades2TrainerModel(services: $0, runLogDirectoryURL: temporary.appendingPathComponent("no-real-game-log"),
                shortcutDefaults: InMemoryDefaults())
        }

        wait { model.backendAvailable && !model.busy }
        check(!model.forceEnableRerolls, "force rerolls unexpectedly enabled")
        check(ShortcutAction.forceEnableRerolls.featureKey == .forceEnableRerolls,
              "shortcut identity does not route to the durable feature")

        let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
        localization.registerModulePresentation(prefix: Hades2GameModule.presentationKeyPrefix) {
            Hades2GameModule.presentationText(key: $0, arguments: $1, language: $2)
        }
        let host = NSHostingView(
            rootView: Hades2GameModule.makeContent(model: model).environmentObject(localization)
        )
        host.frame = NSRect(x: 0, y: 0, width: 1100, height: 1600)
        host.layoutSubtreeIfNeeded()

        check(localization.string(
            TrainerTextToken(key: "hades2.feature.forceEnableRerolls")
        ) == "强制重骰", "Chinese product label drifted")
        localization.language = .en
        check(localization.string(
            TrainerTextToken(key: "hades2.feature.forceEnableRerolls")
        ) == "Force Enable Rerolls", "English product label drifted")

        model.feature(.forceEnableRerolls, value: true)
        wait { !model.busy && model.forceEnableRerolls
            && model.activeFeatures["forceEnableRerolls"] == true }
        check(model.rerolls == 10, "feature enablement changed observed reroll currency")

        model.feature(.forceEnableRerolls, value: false)
        wait { !model.busy && !model.forceEnableRerolls
            && model.activeFeatures["forceEnableRerolls"] == false }

        let trace = try String(
            contentsOf: worker.deletingPathExtension().appendingPathExtension("trace"),
            encoding: .utf8
        )
        let rows = trace.split(separator: "\n").map {
            try! JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any]
        }
        let desired = rows.filter { $0["command"] as? String == "set_desired" }
        check(desired.count == 2, "durable toggle did not use exactly two desired-state writes")
        check(!rows.contains { $0["command"] as? String == "reroll_choice" },
              "obsolete Trainer-issued reroll command was emitted")
        check(!trace.contains("choiceReroll") && !trace.contains("menuToken"),
              "obsolete observed reroll transaction leaked into Host traffic")

        session.stop(suppressTerminationError: true)
        print("hades2_force_enable_rerolls_frontend_ok")
    }
}
'''.replace("__CORE_MODULE__", SWIFT_CORE_MODULE)

GATHERING_SWIFT = r'''
import AppKit
import Foundation
import Hades2
import SwiftUI
import __CORE_MODULE__

private func check(_ value: @autoclosure () -> Bool, _ message: String) { if !value() { fatalError(message) } }
private func pump(_ time: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(time)) }
private func wait(_ message: String = "worker/model did not reach expected state", _ predicate: () -> Bool) {
    let deadline = Date().addingTimeInterval(4)
    while !predicate(), Date() < deadline { pump(0.02) }
    check(predicate(), message)
}

enum GatheringJourney {
    @MainActor static func run(_ args: [String]) throws {
        let python = URL(fileURLWithPath: args[1])
        let worker = URL(fileURLWithPath: args[2])
        let temporary = worker.deletingLastPathComponent()
        let session = TrainerBackendSession(client: BackendClient(process: BackendProcess(executableURL: python, argumentsPrefix: ["-u"])))
        let model = makeFixtureModel(Hades2GameModule.self, session: session,
            logSink: TrainerLogSink(url: temporary.appendingPathComponent("log")),
            backendScriptURL: worker) {
            Hades2TrainerModel(services: $0, runLogDirectoryURL: temporary.appendingPathComponent("no-real-game-log"),
                shortcutDefaults: InMemoryDefaults())
        }

        wait { model.backendAvailable && !model.busy && model.canGenerateGathering(.flora) }
        check(model.gatheringProbabilities.isEmpty && model.gatheringTargets.count == 5, "Native defaults or five observed targets missing")
        let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
        localization.registerModulePresentation(prefix: Hades2GameModule.presentationKeyPrefix) {
            Hades2GameModule.presentationText(key: $0, arguments: $1, language: $2)
        }
        let host = NSHostingView(rootView: Hades2GameModule.makeContent(model: model).environmentObject(localization))
        host.frame = NSRect(x: 0, y: 0, width: 1100, height: 2200)
        host.layoutSubtreeIfNeeded()

        check(model.canMatureGarden && model.gardenScopeToken == "observed-garden", "observed garden must enable its explicit action")
        model.performShortcut(.matureGarden)
        model.performShortcut(.matureGarden)
        wait { !model.busy && !model.canMatureGarden }
        check(model.gardenScopeToken == nil, "native maturity must clear the obsolete target")
        let requests = try String(contentsOf: worker.deletingPathExtension().appendingPathExtension("trace"), encoding: .utf8)
        check(requests.split(separator: "\n").filter { $0.contains("mature_garden") }.count == 1, "pending garden shortcut must not duplicate the one-shot")
        check(model.noticeText.key == "hades2.receipt.completed"
              && model.noticeText.arguments == ["hades2.garden.title"], "garden action must publish its completed receipt")

        let generation = model.editGeneration
        check(model.completeTextEdit(.gathering(.flora), text: "", changed: false, generation: generation).isEmpty,
              "Native focus/blur changed the display into an implied 100%")
        check(model.completeTextEdit(.gathering(.flora), text: "100", generation: generation) == "100",
              "explicit 100% was not accepted from Native")
        wait { !model.busy && model.gatheringProbabilities[.flora] == 100 }
        model.setGatheringProbability(.flora, probability: nil)
        wait { !model.busy && model.gatheringProbabilities[.flora] == nil }
        model.setGatheringProbability(.mining, probability: 0)
        wait { !model.busy && model.gatheringProbabilities[.mining] == 0 }
        model.setGatheringProbability(.mining, probability: 25.5)
        wait { !model.busy && model.gatheringProbabilities[.mining] == 25.5 }
        model.setGatheringProbability(.mining, probability: 101)
        pump(0.1)
        check(model.gatheringProbabilities[.mining] == 25.5, "invalid percentage replaced accepted configuration")
        model.setGatheringProbability(.mining, probability: nil)
        wait { !model.busy && model.gatheringProbabilities.isEmpty }
        model.generateGathering(.flora)
        wait { !model.busy && model.feedbackNotice?.text.key == "hades2.receipt.completed" }
        check(!model.canGenerateGathering(.flora), "completed generation retained stale target")
        let notice = model.feedbackNotice!.text
        let zh = localization.string(notice)
        localization.language = .en
        check(localization.string(notice) != zh, "generation receipt did not localize live")
        check(localization.string("hades2.gathering.family.flora") == "Flora", "native label did not resolve registry")
        localization.language = .zhCN
        check(localization.string("hades2.gathering.family.flora") == "植物", "native bilingual identity drift")
        for (family, expected) in [(Hades2GatheringFamily.mining, "矿藏"), (.digging, "挖掘点"), (.shades, "迷途暗灵"), (.fishing, "钓鱼点")] {
            check(localization.string(family.titleKey) == expected, "native family label drift")
        }
        check(Hades2GameModule.presentationText(key: "hades2.gathering.collection.mining", arguments: [], language: .en).contains("Crescent Pick"), "native tool identity did not reach panel")
        model.generateGathering(.flora)
        pump(0.1)
        let trace = try String(contentsOf: worker.deletingPathExtension().appendingPathExtension("trace"), encoding: .utf8)
        let rows = trace.split(separator: "\n").map { try! JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any] }
        check(rows.filter { $0["command"] as? String == "generate_gathering" }.count == 1, "generation replayed")
        check(rows.filter { $0["command"] as? String == "set_gathering_desired" }.count == 5, "invalid edit sent or Native restore did not send")
        check(!rows.contains { $0["command"] as? String == "status" }, "generation automatically polled")
        check(!Hades2StatePatch([:]).gatheringTargets.isPresent, "sparse envelope cleared observation")
        check(Hades2StatePatch(["gatheringTargets": ["flora": ["available": true, "scopeToken": ""]]]).gatheringTargets.value?[.flora] == nil, "invalid scope became actionable")
        check(Hades2StatePatch(["gatheringProbabilities": ["flora": 101]]).gatheringProbabilities.value == nil, "invalid probability decoded")
        let title = localization.string(Hades2GatheringFamily.mining.titleKey)
        verifyPairedOccurrence(Hades2GatheringPanel(model: model), worker: worker, localization: localization,
            fieldLabel: title + " " + localization.string("hades2.gathering.percent"),
            generateLabel: title + " " + localization.string("hades2.gathering.generate"),
            editCommand: "set_gathering_desired", generateCommand: "generate_gathering",
            idle: { !model.busy && model.canAcceptRuntimeAction })
        model.refreshFromHost()
        wait { !model.busy && model.status == "restart_required" }
        check(model.errorText.key == "hades2.receipt.outcomeUnknown" && !model.canGenerateGathering(.flora), "uncertain generation lost restart instruction or stayed actionable")
        model.generateGathering(.mining)
        pump(0.1)
        check(model.canEditDesired && !model.canGenerateGathering(.mining),
              "missing room owner also blocked durable probability editing")
        model.setGatheringProbability(.mining, probability: 70)
        wait { !model.busy && model.gatheringProbabilities[.mining] == 70 }
        session.stop(suppressTerminationError: true)

        // Start a real Context with an offline model. The worker holds the
        // durable edit replies while the monitor discovers a target without
        // a launch grant. Desired acknowledgments must survive that boundary.
        let preferenceWorker = temporary.appendingPathComponent("offline-preferences.py")
        try FileManager.default.copyItem(at: worker, to: preferenceWorker)
        let preferenceSession = TrainerBackendSession(client: BackendClient(process: BackendProcess(
            executableURL: python, argumentsPrefix: ["-u"])))
        var target = TrainerTargetObservation(isRunning: false, launchGeneration: 0)
        let monitor = TrainerTargetProcessMonitor(snapshot: { target })
        let context = TrainerGameContext<Hades2GameModule>(session: preferenceSession,
            backendScriptURL: preferenceWorker, logSink: TrainerLogSink(url: temporary.appendingPathComponent("offline.log")),
            targetMonitor: monitor) {
            Hades2TrainerModel(services: $0, runLogDirectoryURL: temporary.appendingPathComponent("offline-run-log"),
                shortcutDefaults: InMemoryDefaults())
        }
        defer { preferenceSession.stop() }
        let offlineModel = context.model
        wait("offline preferences did not load") {
            !offlineModel.connected && !offlineModel.busy && offlineModel.chaosGateProbability == 35
        }
        let preferenceTrace = preferenceWorker.deletingPathExtension().appendingPathExtension("trace")
        let preferenceRelease = preferenceWorker.deletingPathExtension().appendingPathExtension("release")
        offlineModel.setGatheringProbability(.mining, probability: 55)
        wait("offline probability request did not start") {
            (try? String(contentsOf: preferenceTrace, encoding: .utf8))?.contains("set_gathering_desired") == true
        }
        offlineModel.setChaosGateProbability(nil)
        offlineModel.loadProfile("Fixture locks")
        target = .init(isRunning: true, launchGeneration: 0, processIdentifier: 6161)
        monitor.refresh()
        // This request is admitted against current presence, but dispatches
        // before a verified PID projection. Its sparse reply still carries
        // state from the worker's previous projection.
        offlineModel.setGatheringProbability(.fishing, probability: 70)
        offlineModel.runDiagnostics()
        try Data().write(to: preferenceRelease)
        wait("offline acknowledgments did not complete") { !offlineModel.busy }
        check(offlineModel.gatheringProbabilities == [.mining: 55, .fishing: 70] && offlineModel.chaosGateProbability == nil,
              "target discovery discarded an acknowledged offline desired probability")
        check(offlineModel.desiredLocks.vitals["health"] == ["current": 60, "max": 100]
                && offlineModel.desiredLocks.rerolls == 3 && offlineModel.desiredLocks.resources["Money"] == 41
                && offlineModel.desiredLocks.biomeTime && offlineModel.desiredLocks.stats["grasp"] == 30,
              "target discovery discarded a pending durable profile lock")
        check(!offlineModel.healthLocked && !offlineModel.rerollsLocked && offlineModel.rerolls == nil
                && !offlineModel.moneyLocked && offlineModel.money == nil && !offlineModel.biomeTimeLocked
                && !offlineModel.graspLocked && offlineModel.graspValue == nil,
              "an independent desired acknowledgement created live lock observations")
        check(offlineModel.resources.isEmpty && offlineModel.elements.map(\.id) == ElementCount.ids
                && offlineModel.elements.allSatisfy { $0.count == nil && !$0.locked }
                && offlineModel.desiredLocks.resources["MetaCurrency"] == 52 && offlineModel.desiredLocks.elements["Fire"] == 10,
              "resource or element lock intent became an observation or lost its pending target")
        check(offlineModel.status == "disconnected" && offlineModel.health == nil && offlineModel.biomeTime == nil
                && offlineModel.dodgeValue == nil && offlineModel.gardenScopeToken == nil,
              "a durable acknowledgment restored runtime data from the prior observation")
        check(offlineModel.diagnostics.filter(\.ok).count == 1 && offlineModel.diagnostics.first?.name.key == "Worker verified",
              "a diagnostics reply was discarded while its worker had no verified target baseline")
        offlineModel.refreshFromHost()
        wait("a current full detached snapshot was rejected") {
            !offlineModel.busy && offlineModel.warning == "verified detached snapshot"
        }
        check(offlineModel.resources.map(\.id) == ["MetaCurrency"]
                && offlineModel.elements.filter { $0.count != nil }.map(\.id) == ["Fire"],
              "unobserved resource or element appeared as zero in the detached snapshot")
        print("hades2_gathering_frontend_ok")
    }
}
'''.replace("__CORE_MODULE__", SWIFT_CORE_MODULE)

MAIN_SWIFT = """import Foundation

@main
struct Hades2PanelsRunner {
    @MainActor
    static func main() throws {
        let raw = CommandLine.arguments
        guard raw.count >= 2 else {
            fputs("expected subcommand\\n", stderr)
            exit(2)
        }
        let args = [raw[0]] + Array(raw.dropFirst(2))
        switch raw[1] {
        case "chaos-gate":
            try ChaosGateJourney.run(args)
        case "force-enable-rerolls":
            try ForceEnableRerollsJourney.run(args)
        case "gathering":
            try GatheringJourney.run(args)
        default:
            fputs("unknown subcommand: \\(raw[1])\\n", stderr)
            exit(2)
        }
    }
}
"""

with tempfile.TemporaryDirectory(prefix="mgt-hades2-panels-") as build_dir:
    build_root = Path(build_dir)
    sources = []
    for name, body in (
        ("ChaosGateJourney.swift", CHAOS_GATE_SWIFT),
        ("ForceEnableRerollsJourney.swift", FORCE_REROLLS_SWIFT),
        ("GatheringJourney.swift", GATHERING_SWIFT),
        ("Main.swift", MAIN_SWIFT),
    ):
        path = build_root / name
        path.write_text(body, encoding="utf-8")
        sources.append(path)

    binary = build_root / "hades2_panels"
    compile_swift_test(
        games=("hades2",),
        harness_sources=[
            ROOT / "tests/fixtures/swift/TrainerBackendFixture.swift",
            ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
            ROOT / "tests/fixtures/swift/NativeAccessibility.swift",
            *sources,
        ],
        output=binary,
        swiftc=SWIFTC,
    )

    failures: list[str] = []
    for subcommand, worker_body, journey in (
        ("chaos-gate", CHAOS_GATE_WORKER, "native.hades2_chaos_gate_frontend"),
        ("force-enable-rerolls", FORCE_REROLLS_WORKER, "native.hades2_force_enable_rerolls_frontend"),
        ("gathering", GATHERING_WORKER, "native.hades2_gathering_frontend"),
    ):
        with tempfile.TemporaryDirectory(prefix=f"mgt-{subcommand}-") as td:
            temp = Path(td)
            worker = temp / "worker.py"
            home = temp / "home"
            home.mkdir()
            worker.write_text(worker_body, encoding="utf-8")
            try:
                proc = launch_fixture(
                    [str(binary), subcommand, FixtureWorker(PYTHON), str(worker)],
                    env=dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home)),
                    capture_output=True,
                    text=True,
                    journey=journey,
                    budgets=JOURNEY_BUDGETS,
                )
                if proc.stdout:
                    print(proc.stdout.strip())
                if proc.returncode != 0:
                    if proc.stderr:
                        print(proc.stderr, file=sys.stderr)
                    raise RuntimeError(f"{journey} exited with status {proc.returncode}")
            except (Exception, SystemExit) as exc:
                print(f"FAILED {journey}: {exc}", file=sys.stderr, flush=True)
                failures.append(f"{journey}: {exc}")
    if failures:
        raise SystemExit(
            f"{len(failures)} hades2 panel journey(s) failed: " + "; ".join(failures)
        )
