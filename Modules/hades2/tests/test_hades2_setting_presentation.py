"""Rendered setting edits in the real Host, using only a local fixture worker."""

MGT_PLATFORM = "macos"

import json
import os
import shutil
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))
sys.path.insert(0, str(ROOT / "Backend"))
from core.protocol import HOST_PROTOCOL_VERSION
from macos_fixture_policy import FixtureWorker, launch_fixture
from swift_test_compiler import compile_swift_test

WORKER = r'''
import json, pathlib, sys, time
root = pathlib.Path(__file__).parent
connected = root.name != "offline"
state = {
    "connected": connected, "status": "ready" if connected else "disconnected",
    "featureSupport": {"invincibility": True, "gameSpeed": True},
    "desiredFeatures": {"invincibility": False}, "gameSpeed": 1.0,
    "capabilities": {"sellTraits": connected, "setFeature": connected},
}
for line in sys.stdin:
    request = json.loads(line)
    command = request["command"]
    params = request.get("params", {})
    with (root / "commands").open("a") as log:
        print(command, file=log)
    if (root / "hold").exists():
        (root / "hold").unlink()
        deadline = time.monotonic() + 10
        while not (root / "release").exists() and time.monotonic() < deadline:
            time.sleep(.01)
        (root / "release").unlink()
    ok = not (root / "reject").exists()
    if ok and command == "set_desired":
        key, value = params["feature"], params["value"]
        if key in {"gameSpeed", "damageMultiplier"}:
            state[key] = value
        else:
            state["desiredFeatures"][key] = value
            if connected:
                state["activeFeatures"] = state["desiredFeatures"]
    if ok and command == "set_boon_rarity_desired":
        state["boonRarity"] = params
    reply = {
        "type": "result", "id": request["id"], "protocolVersion": HOST_VERSION,
        "moduleProtocolVersion": MODULE_VERSION, "gameID": "hades2", "ok": ok,
        "result" if ok else "state": state,
    }
    if not ok:
        reply["error"] = {"code": "invalid_request", "presentation": "hades2.error.invalidRequest"}
    print(json.dumps(reply), flush=True)
'''

HARNESS = r'''
import AppKit
import SwiftUI

@main @MainActor
struct SettingEditJourney {
    static func main() throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        enableNativeAccessibility()
        let worker = URL(fileURLWithPath: CommandLine.arguments[1])
        let python = URL(fileURLWithPath: CommandLine.arguments[2])
        let folder = worker.deletingLastPathComponent()
        let connected = folder.lastPathComponent != "offline"
        func file(_ name: String) -> URL { folder.appendingPathComponent(name) }
        func fail(_ message: String) -> Never {
            fputs("FAIL \(folder.lastPathComponent): \(message)\n", stderr)
            exit(1)
        }
        func check(_ value: Bool, _ message: String) {
            if !value { fail(message) }
        }
        func pump(_ seconds: Double) {
            RunLoop.current.run(until: Date().addingTimeInterval(seconds))
        }
        func wait(_ label: String, _ condition: () -> Bool) {
            let deadline = Date().addingTimeInterval(5)
            while !condition() {
                if Date() >= deadline { fail(label) }
                pump(0.015)
            }
        }

        let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
        localization.language = .en
        let session = TrainerBackendSession(
            client: BackendClient(process: BackendProcess(executableURL: python, forceKillDelay: 0.1)))
        defer { session.stop() }
        let context = TrainerGameContext<Hades2GameModule>(
            session: session, backendScriptURL: worker, logSink: TrainerLogSink(url: file("host.log")),
            targetMonitor: TrainerTargetProcessMonitor(snapshot: { .init(isRunning: false, launchGeneration: 0) }),
            localization: localization,
            makeModel: { Hades2TrainerModel(services: $0, runLogDirectoryURL: folder,
                                           shortcutDefaults: InMemoryDefaults()) })
        let model = context.model
        wait("startup") { model.backendAvailable && !model.busy && model.connected == connected }
        let app = TrainerApplicationCoordinator(contexts: [AnyTrainerGameContext(context)], localization: localization)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 3300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: TrainerGamePages(application: app)
            .environmentObject(localization).trainerTheme(.standard))
        window.contentView = host
        let primary = connected ? "host.disconnectGame" : "host.launchGame"
        let sell = "hades2.spawn.open"
        let actions = [primary, "host.refreshStatus", "host.disableAll"] + (connected ? [sell] : [])
        let idle = ["hades2.manage.profiles", "hades2.manage.diagnostics"] + (connected ? [] : ["hades2.manage.prepareSigning"])
        let keys = actions + idle
        func buttons() -> [String: NativeAccessibilityControl] {
            host.layoutSubtreeIfNeeded()
            let controls = nativeAccessibilityControls(host).filter { $0.role == "AXButton" }
            var result = [String: NativeAccessibilityControl]()
            for key in keys {
                let label = localization.string(key)
                result[key] = controls.first { $0.label == label }
            }
            return result
        }
        func ready() -> Bool {
            guard !model.busy else { return false }
            let controls = buttons()
            return keys.allSatisfy { controls[$0]?.enabled == true }
        }
        wait("initial sidebar/workbench state: \(keys)", ready)
        pump(0.45)
        let header = nativeAccessibilityControls(host).first { $0.identifier == "host.game.hades2" }!
        let baseline = buttons()
        let samples = ([header] + keys.map { baseline[$0]! }).map { SettingEditPaint(host, $0) }
        func hold(_ edit: () -> Void) throws {
            try Data().write(to: file("hold"))
            edit()
            wait("request was not held") { model.busy && !FileManager.default.fileExists(atPath: file("hold").path) }
        }
        func release() throws {
            try Data().write(to: file("release"))
            wait("idle and enabled", ready)
            pump(0.35)
        }
        try hold { model.refreshFromHost() }
        pump(0.38)
        let busy = samples.map { $0.delta() }
        check(busy.allSatisfy { $0 > 0 }, "Refresh did not visibly change header/buttons: \(busy)")
        try release()
        func checkPaint(_ label: String) {
            let deltas = samples.map { $0.delta() }
            check(zip(deltas, busy).allSatisfy { $0 * 3 < $1 }, "visible flash during \(label): \(deltas) vs \(busy)")
        }
        checkPaint("baseline")
        for edit in ["feature", "rejected feature", "rarity", "speed", "multiplier", "gathering", "chaos"] {
            let reject = edit == "rejected feature"
            if reject { try Data().write(to: file("reject")) }
            var receipt: Bool?
            try hold {
                switch edit {
                case "speed": model.setGameSpeed("1.7")
                case "multiplier": model.setMultiplier("damageMultiplier", text: "1.5")
                case "gathering": model.setGatheringProbability(.mining, probability: 73)
                case "chaos": model.setChaosGateProbability(37)
                case "rarity": model.setBoonRarity(target: "Rare", forceLegendary: true, forceDuo: false)
                default: model.feature(.invincibility, value: !reject) { receipt = $0 }
                }
            }
            let blocking = edit.hasSuffix("feature")
            for delay in [0.09, 0.30] {
                pump(delay)
                checkPaint(edit)
                let controls = buttons()
                check(actions.allSatisfy { controls[$0]?.enabled == !blocking }
                    && idle.allSatisfy { controls[$0]?.enabled == false }, "wrong action admission for \(edit)")
            }
            if blocking {
                check(model.isFeatureActivationPending(.invincibility) && !model.hostActionsEnabled &&
                      !model.canAcceptRuntimeAction && !model.openSellTraits(), "conflicting action admitted")
                for control in buttons().values { _ = control.press() }
                if connected && !reject {
                    // The same panel holds local controls and worker actions.
                    // A reservation must not disable browsing/filtering.
                    let catalog = ["FixtureA", "FixtureB"].map {
                        ["id": $0, "name": $0, "kind": "trait", "group": "exact", "acquisitionMode": "direct"]
                    }
                    model.applyBackendPayload(["boons": [], "rewards": catalog])
                    model.exactBoonSearch = "FixtureB"
                    wait("local catalog did not filter") {
                        model.filteredExactBoonOptions.map(\.id) == ["FixtureB"]
                            && nativeAccessibilityControls(host).contains { $0.identifier == "trainer.search.clear" }
                    }
                    let target = namedNativeControl(host, role: "AXPopUpButton",
                                                    name: localization.string("hades2.spawn.exactTarget"))
                    let clear = nativeAccessibilityControls(host).first { $0.identifier == "trainer.search.clear" }
                    check(target?.enabled == true && clear?.enabled == true, "local catalog blocked by setting")
                    _ = clear?.press()
                    wait("local search could not clear during reservation") {
                        model.exactBoonSearch.isEmpty && model.filteredExactBoonOptions.count == 2 && model.busy
                    }
                }
                if connected && reject {
                    let idx = 1 + keys.firstIndex(of: sell)!
                    model.capabilities["sellTraits"] = false
                    pump(0.35)
                    check(samples[idx].delta() * 2 >= busy[idx], "suppressed genuine capability loss")
                    model.capabilities["sellTraits"] = true
                    pump(0.35)
                    checkPaint("eligibility recovered while reserved")
                    check(buttons()[sell]?.enabled == false, "recovery bypassed reservation")
                }
            }
            try release()
            if reject { try FileManager.default.removeItem(at: file("reject")) }
            checkPaint(edit + " settled")
            if blocking {
                check(receipt == !reject && !model.isFeatureActivationPending(.invincibility) && model.invincibility,
                      "wrong ACK/rejection or retained pending state")
            }
        }
        let commands = try String(contentsOf: file("commands"), encoding: .utf8).split(separator: "\n")
        check(commands.suffix(7) == ["set_desired", "set_desired", "set_boon_rarity_desired", "set_desired",
            "set_desired", "set_gathering_desired", "set_chaos_gate_desired"],
            "unexpected competing action: \(commands)")

        // A queue of settings stays stable. The latest intent owns the
        // optimistic value and a following real action must still dim.
        try hold { model.feature(.invincibility, value: false) }
        model.feature(.invincibility, value: true)
        model.setGameSpeed("1.3")
        model.setGameSpeed("1.4")
        pump(0.38)
        checkPaint("queued settings")
        check(model.invincibility && !model.hostActionsEnabled, "queued intent/admission")
        try release()
        checkPaint("queue drained")
        check(model.invincibility && model.gameSpeed == 1.4, "latest setting lost")
        try hold { model.setGameSpeed("1.6") }
        check(model.hostActionsEnabled, "FIFO action should be admitted")
        model.refreshFromHost()
        check(!model.hostActionsEnabled, "queued Refresh did not close admission")
        wait("settings concealed a real queued Refresh") {
            let mixed = samples.map { $0.delta() }
            return model.busy && zip(mixed, busy).allSatisfy { $0 * 2 >= $1 }
        }
        try release()
        checkPaint("mixed queue drained")
        print("hades2_setting_presentation_ok \(folder.lastPathComponent) busy contrast: \(busy)")
    }
}
'''

with tempfile.TemporaryDirectory(prefix="mgt-hades2-edit-paint-") as td:
    root = Path(td)
    for language in ("en", "zh-CN"):
        destination = root / f"{language}.lproj"
        destination.mkdir()
        shutil.copy2(ROOT / "Resources/Localization" / f"{language}.lproj/Host.strings", destination)
    main = root / "main.swift"
    main.write_text(HARNESS)
    binary = root / "fixture"
    # Same simulated system preference path as the Hades I fixture.
    patched = {}
    setting = r"@Environment(\.accessibilityReduceMotion) private var reduceMotion"
    for relative in ("TrainerSidebar.swift", "Components/TrainerStatusControls.swift", "Components/TrainerListControls.swift"):
        source = ROOT / "Sources/Core/UI" / relative
        patched[source] = root / source.name
        content = source.read_text()
        assert setting in content
        patched[source].write_text(content.replace(
            setting, setting.replace("var reduceMotion", "var systemReduceMotion")
            + '\n    private var reduceMotion: Bool { CommandLine.arguments.last == "reduced" || systemReduceMotion }'
        ))
    compile_swift_test(games=("hades2",), patched=patched, harness_sources=[
        ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
        ROOT / "tests/fixtures/swift/NativeAccessibility.swift",
        ROOT / "tests/fixtures/swift/SettingEditPaint.swift",
        main,
    ], output=binary, cwd=ROOT)
    proto = json.loads((ROOT / "Modules/hades2/module.json").read_text())["protocolVersion"]
    failures = []
    for case in ("connected", "offline", "reduced"):
        folder = root / case
        folder.mkdir()
        worker = folder / "worker.py"
        worker.write_text(WORKER.replace("HOST_VERSION", str(HOST_PROTOCOL_VERSION)).replace("MODULE_VERSION", str(proto)))
        result = launch_fixture(
            [str(binary), str(worker), FixtureWorker(sys.executable), case],
            journey="native.hades2_setting_presentation", provisional=True,
            diagnostics=(folder / "commands", folder / "host.log"),
            capture_output=True, text=True,
            env={**os.environ, "HOME": str(folder), "CFFIXED_USER_HOME": str(folder)},
        )
        print(case, result.stdout, result.stderr, sep="\n")
        if result.returncode:
            failures.append(case)
    assert not failures, failures
