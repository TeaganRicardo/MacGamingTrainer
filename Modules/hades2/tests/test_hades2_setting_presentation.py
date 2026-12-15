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
    hold = root / "hold"
    if hold.exists() and hold.read_text() == command:
        held = root / "held"
        hold.rename(held)
        release = root / "release"
        deadline = time.monotonic() + 25
        while not release.exists():
            assert time.monotonic() < deadline, f"fixture did not release {command}"
            time.sleep(.01)
        release.unlink()
        held.unlink()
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

// Draw the actual workbench once per sampled frame. Compare the same AX
// rectangles as individual controls, but crop them from that one bitmap.
@MainActor
private struct WorkbenchPaint {
    let host: NSView
    let regions: [NSRect]
    let ready: [[UInt8]]

    init(_ host: NSView, controls: [NativeAccessibilityControl]) {
        self.host = host
        regions = controls.map { host.convert(host.window!.convertFromScreen($0.frame), from: nil).integral }
        ready = Self.capture(host, regions)
    }

    private static func capture(_ host: NSView, _ regions: [NSRect]) -> [[UInt8]] {
        autoreleasepool {
            let area = regions.reduce(NSRect.null) { $0.union($1) }
            host.layoutSubtreeIfNeeded()
            guard host.bounds.contains(area),
                  let bitmap = host.bitmapImageRepForCachingDisplay(in: area) else {
                fatalError("Controls outside the rendered workbench: \(area)")
            }
            let graphics = NSGraphicsContext(bitmapImageRep: bitmap)!
            let context = graphics.cgContext
            context.translateBy(x: -area.minX, y: -area.minY)
            // The destination is bottom-up; AppKit flips a flipped view about
            // the dirty rect while drawing. Match that transform in the clip.
            let clips = host.isFlipped ? regions.map {
                CGRect(x: $0.minX, y: area.minY + area.maxY - $0.maxY, width: $0.width, height: $0.height)
            } : regions
            context.clip(to: clips)
            host.displayIgnoringOpacity(area, in: graphics)
            guard !bitmap.isPlanar, let bytes = bitmap.bitmapData else { fatalError("No workbench pixels") }

            let scaleX = CGFloat(bitmap.pixelsWide) / area.width
            let scaleY = CGFloat(bitmap.pixelsHigh) / area.height
            let bytesPerPixel = bitmap.bitsPerPixel / 8
            return regions.map { rect in
                let left = Int(((rect.minX - area.minX) * scaleX).rounded())
                let top = host.isFlipped ? rect.minY - area.minY : area.maxY - rect.maxY
                let row = Int((top * scaleY).rounded())
                let width = Int((rect.width * scaleX).rounded())
                let height = Int((rect.height * scaleY).rounded())
                return (0..<height).flatMap { y in
                    let start = bytes + (row + y) * bitmap.bytesPerRow + left * bytesPerPixel
                    return Array(UnsafeBufferPointer(start: start, count: width * bytesPerPixel))
                }
            }
        }
    }

    private static func difference(_ a: [UInt8], _ b: [UInt8]) -> Int {
        precondition(a.count == b.count)
        return zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
    }

    func deltas() -> [Int] {
        zip(Self.capture(host, regions), ready).map { Self.difference($0.0, $0.1) }
    }

    func delta(at index: Int) -> Int {
        Self.difference(Self.capture(host, [regions[index]])[0], ready[index])
    }
}

@main @MainActor
struct SettingEditJourney {
    enum Episode: String {
        case toggles, values, occurrences

        var edits: [String] {
            switch self {
            case .toggles: ["feature", "rejected feature"]
            case .values: ["rarity", "speed", "multiplier"]
            case .occurrences: ["gathering", "chaos"]
            }
        }
    }

    static func main() throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        enableNativeAccessibility()
        let worker = URL(fileURLWithPath: CommandLine.arguments[1])
        let python = URL(fileURLWithPath: CommandLine.arguments[2])
        let folder = worker.deletingLastPathComponent()
        let episode = Episode(rawValue: CommandLine.arguments[3])!
        let connected = folder.lastPathComponent != "offline"
        let caseName = "\(folder.lastPathComponent)/\(episode.rawValue)"
        func file(_ name: String) -> URL { folder.appendingPathComponent(name) }
        func phase(_ name: String) {
            try! "\(caseName): \(name)".write(to: file("native-phase.txt"), atomically: true, encoding: .utf8)
        }
        phase("start fixture worker")
        func fail(_ message: String) -> Never {
            fputs("FAIL \(caseName): \(message)\n", stderr)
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
        func commands() -> [String] {
            let text = (try? String(contentsOf: file("commands"), encoding: .utf8)) ?? ""
            return text.split(separator: "\n").map(String.init)
        }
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
        phase("mount native workbench")
        if connected && episode == .toggles {
            let catalog = ["FixtureA", "FixtureB"].map {
                ["id": $0, "name": $0, "kind": "trait", "group": "exact", "acquisitionMode": "direct"]
            }
            model.applyBackendPayload(["boons": [], "rewards": catalog])
        }
        wait("initial sidebar/workbench state: \(keys)", ready)
        pump(0.45)
        let header = nativeAccessibilityControls(host).first { $0.identifier == "host.game.hades2" }!
        let baseline = buttons()
        let paint = WorkbenchPaint(host, controls: [header] + keys.map { baseline[$0]! })
        var expectedCommands = commands()
        let refresh = connected ? "status" : "scan"
        func checkCommands(_ phase: String) {
            let actual = commands()
            check(actual == expectedCommands, "\(phase) sent unexpected commands: \(actual), expected \(expectedCommands)")
        }
        func hold(_ command: String, _ edit: () -> Void) throws {
            expectedCommands.append(command)
            try Data(command.utf8).write(to: file("hold"), options: .atomic)
            edit()
            wait("worker did not hold \(command)") {
                model.busy && FileManager.default.fileExists(atPath: file("held").path)
            }
            checkCommands("holding \(command)")
        }
        func release(_ label: String, settled: () -> Bool = { true }) throws {
            phase("\(label): release and settle")
            check(model.busy && FileManager.default.fileExists(atPath: file("held").path),
                  "\(label) stopped being held before release")
            try Data().write(to: file("release"))
            wait("\(label) did not settle and restore control admission") {
                !FileManager.default.fileExists(atPath: file("held").path) && settled() && ready()
            }
            pump(0.35)
            check(ready(), "\(label) returned to busy or lost control admission after settling")
            checkCommands(label)
        }
        phase("calibrate true Refresh")
        try hold(refresh) { model.refreshFromHost() }
        pump(0.38)
        let busy = paint.deltas()
        check(busy.allSatisfy { $0 > 0 }, "Refresh did not visibly change header/buttons: \(busy)")
        try release("Refresh contrast")
        func checkPaint(_ label: String) {
            phase("\(label): sample pixels")
            let deltas = paint.deltas()
            check(zip(deltas, busy).allSatisfy { $0 * 3 < $1 }, "visible flash during \(label): \(deltas) vs \(busy)")
        }
        checkPaint("baseline")
        for edit in episode.edits {
            phase("\(edit): submit")
            let reject = edit == "rejected feature"
            if reject { try Data().write(to: file("reject")) }
            var receipt: Bool?
            let command: String
            switch edit {
            case "rarity": command = "set_boon_rarity_desired"
            case "gathering": command = "set_gathering_desired"
            case "chaos": command = "set_chaos_gate_desired"
            default: command = "set_desired"
            }
            try hold(command) {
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
                phase("\(edit): input and genuine eligibility")
                check(model.isFeatureActivationPending(.invincibility) && !model.hostActionsEnabled &&
                      !model.canAcceptRuntimeAction && !model.openSellTraits(), "conflicting action admitted")
                for control in buttons().values { _ = control.press() }
                // AX actions may be delivered on a later main-loop turn.
                // Process them while this exact request is still held.
                pump(0.12)
                check(model.isFeatureActivationPending(.invincibility) && !model.hostActionsEnabled,
                      "AX probe outlived the reservation")
                checkCommands("AX probe")
                if connected && !reject {
                    // The same panel holds local controls and worker actions.
                    // A reservation must not disable browsing/filtering.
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
                    check(paint.delta(at: idx) * 2 >= busy[idx], "suppressed genuine capability loss")
                    model.capabilities["sellTraits"] = true
                    pump(0.35)
                    checkPaint("eligibility recovered while reserved")
                    check(buttons()[sell]?.enabled == false, "recovery bypassed reservation")
                }
            }
            try release(edit) { !blocking || receipt != nil }
            if reject { try FileManager.default.removeItem(at: file("reject")) }
            checkPaint(edit + " settled")
            if blocking {
                check(receipt == !reject && !model.isFeatureActivationPending(.invincibility) && model.invincibility,
                      "wrong ACK/rejection or retained pending state")
            }
        }
        if episode == .toggles {
            // Retain the acknowledged toggle from the two edits above so the
            // temporary older intent and winning newer intent really differ.
            phase("queue rapid settings")
            try hold("set_desired") { model.feature(.invincibility, value: false) }
            model.feature(.invincibility, value: true)
            model.setGameSpeed("1.3")
            model.setGameSpeed("1.4")
            pump(0.38)
            checkPaint("queued settings")
            check(model.invincibility && !model.hostActionsEnabled, "queued intent/admission")
            expectedCommands += ["set_desired", "set_desired", "set_desired"]
            try release("queued settings") { model.invincibility && model.gameSpeed == 1.4 }
            checkPaint("queue drained")
            check(model.invincibility && model.gameSpeed == 1.4, "latest setting lost")
        }
        if episode == .occurrences {
            phase("queue a real Refresh behind a FIFO edit")
            try hold("set_desired") { model.setGameSpeed("1.6") }
            check(model.hostActionsEnabled, "FIFO action should be admitted")
            model.refreshFromHost()
            check(!model.hostActionsEnabled, "queued Refresh did not close admission")
            // Only the status dot transitions its color. Let AppKit finish
            // that animation before rendering every other control once.
            pump(0.38)
            wait("settings concealed the status dot for queued Refresh") {
                model.busy && paint.delta(at: 0) * 2 >= busy[0]
            }
            let mixed = paint.deltas()
            check(model.busy && zip(mixed, busy).allSatisfy { $0 * 2 >= $1 },
                  "queued Refresh did not visibly change the dot and buttons: \(mixed) vs \(busy)")
            expectedCommands.append(refresh)
            try release("mixed queue")
            checkPaint("mixed queue drained")
        }
        phase("done")
        print("hades2_setting_presentation_ok \(caseName) busy contrast: \(busy)")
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
    # Deliberately parking the fake worker while rendering the native page must
    # not trip transport recovery. This changes only the fixture compiler input;
    # the shipped settings timeout and its recovery checks are unchanged.
    commands = ROOT / "Modules/hades2/frontend/Generated/Hades2Command.generated.swift"
    timeout = "    var timeout: TimeInterval {\n        switch self {\n"
    content = commands.read_text()
    assert content.count(timeout) == 1
    patched[commands] = root / commands.name
    patched[commands].write_text(content.replace(
        timeout, timeout + "        case .setDesired, .setBoonRarityDesired, .setGatheringDesired, .setChaosGateDesired: return 30.0\n"
    ))
    compile_swift_test(games=("hades2",), patched=patched, harness_sources=[
        ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
        ROOT / "tests/fixtures/swift/NativeAccessibility.swift",
        main,
    ], output=binary, cwd=ROOT)
    proto = json.loads((ROOT / "Modules/hades2/module.json").read_text())["protocolVersion"]
    failures = []
    # Reuse the binary and fake worker, but give independent edits separate
    # native windows and watchdogs. The held/ACK sequences stay in one window.
    cases = ("connected", "offline", "reduced")
    episodes = ("toggles", "values", "occurrences")
    for case, episode in ((case, episode) for case in cases for episode in episodes):
        folder = root / episode / case
        folder.mkdir(parents=True)
        worker = folder / "worker.py"
        worker.write_text(WORKER.replace("HOST_VERSION", str(HOST_PROTOCOL_VERSION)).replace("MODULE_VERSION", str(proto)))
        result = launch_fixture(
            [str(binary), str(worker), FixtureWorker(sys.executable), episode, case],
            journey="native.hades2_setting_presentation", provisional=True,
            phase_file=folder / "native-phase.txt",
            diagnostics=(folder / "commands", folder / "host.log"),
            capture_output=True, text=True,
            env={**os.environ, "HOME": str(folder), "CFFIXED_USER_HOME": str(folder)},
        )
        print(f"{case}/{episode}", result.stdout, result.stderr, sep="\n")
        if result.returncode:
            failures.append(f"{case}/{episode}")
            for name in ("commands", "host.log"):
                if (folder / name).exists():
                    print(f"{case}/{episode} {name}:\n{(folder / name).read_text()}", file=sys.stderr)
    assert not failures, failures
