"""Exercise the actual Dead Cells Values inputs and scoped write receipt."""
MGT_PLATFORM = "macos"

import json
import os
from pathlib import Path
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))
from macos_fixture_policy import FixtureWorker, launch_fixture  # noqa: E402
from swift_test_compiler import compile_swift_test, main_actor_entrypoint  # noqa: E402


WORKER = r"""
import argparse
import json
from pathlib import Path
import sys
import time

parser = argparse.ArgumentParser()
parser.add_argument("--game", required=True)
args, _ = parser.parse_known_args()
folder = Path(__file__).parent
state = json.loads((folder / "run.json").read_text())
for line in sys.stdin:
    request = json.loads(line)
    if request["command"] == "live_set":
        params = request["params"]
        with (folder / "writes.jsonl").open("a") as sink:
            sink.write(json.dumps(params) + "\n")
        deadline = time.monotonic() + 6
        while not (folder / "reply").exists() and time.monotonic() < deadline:
            time.sleep(0.005)
        assert (folder / "reply").exists(), "Host never released the Gold reply"
        row = next(row for row in state["rows"] if row["id"] == params["field"])
        if params["field"] != "blueprintDropChance":  # Exercise the unchanged native readback.
            row["value"] = params["value"]
    if (folder / "wardrobe-status.json").exists() and request["command"] == "live_state":
        state = json.loads((folder / "wardrobe-status.json").read_text())
        (folder / "wardrobe-status-read").touch()
    print(json.dumps({
        "type": "result", "id": request["id"], "protocolVersion": 6,
        "moduleProtocolVersion": __MODULE_PROTOCOL__, "gameID": args.game, "ok": True,
        "result": {"live": state}, "targetScope": {"kind": "process", "pid": state["pid"]},
    }), flush=True)
"""

JOURNEY = r"""
func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fatalError(message) }
}

func wait(_ message: String, _ ready: () -> Bool) {
    let deadline = Date().addingTimeInterval(5)
    while !ready() && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
    check(ready(), message)
}

_ = NSApplication.shared.setActivationPolicy(.prohibited)
let arguments = CommandLine.arguments
let folder = URL(fileURLWithPath: arguments[3])
let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
localization.language = .en
let monitor = TrainerTargetProcessMonitor(snapshot: {
    TrainerTargetObservation(isRunning: true, launchGeneration: 1, processIdentifier: 4242)
})
let session = TrainerBackendSession(client: BackendClient(process:
    BackendProcess(executableURL: URL(fileURLWithPath: arguments[1]), argumentsPrefix: ["-u"])))
let context = TrainerGameContext<DeadCellsGameModule>(
    session: session, backendScriptURL: URL(fileURLWithPath: arguments[2]),
    logSink: TrainerLogSink(url: folder.appendingPathComponent("trainer.log")),
    targetMonitor: monitor, localization: localization,
    makeModel: { DeadCellsModel(services: $0, defaults: InMemoryDefaults()) }
)
let model = context.model
wait("synthetic run never became ready") { model.liveReady && !model.busy }
model.numericControlsExpanded = true
let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 850),
                      styleMask: [.titled], backing: .buffered, defer: false)
window.isReleasedWhenClosed = false
defer { window.close() }
let host = NSHostingView(rootView: DeadCellsValuesSection(model: model)
    .environmentObject(localization).trainerTheme(.standard))
window.contentView = host
enableNativeAccessibility()
let healthTitle = localization.string("deadcells.vital.health")
let maximumLabel = localization.localized("host.input.maximumValue", arguments: [healthTitle])
let currentLabel = localization.localized("host.input.currentValue", arguments: [healthTitle])
let goldLabel = localization.string("deadcells.metric.gold")
let malaiseLabel = localization.string("deadcells.metric.malaise")
let blueprintTitle = localization.string("deadcells.field.blueprintDropChance")
func blueprintField() -> NSTextField? {
    host.layoutSubtreeIfNeeded()
    return fields(host).first { $0.accessibilityLabel()?.hasPrefix(blueprintTitle) == true }
}
let primaryAmmo = localization.string("deadcells.metric.ammo.primary")
let secondaryAmmo = localization.string("deadcells.metric.ammo.secondary")
let fragmentsLabel = localization.string("deadcells.field.scrollFragments")
let bossCellsLabel = localization.string("deadcells.field.activeBossCells")

func fields(_ view: NSView) -> [NSTextField] {
    ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(fields)
}

func field(_ label: String) -> NSTextField? {
    host.layoutSubtreeIfNeeded()
    return fields(host).first { $0.accessibilityLabel() == label }
}

func focus(_ field: NSTextField) -> NSTextView {
    field.selectText(nil)
    guard let editor = field.currentEditor() as? NSTextView else { fatalError("no native editor") }
    return editor
}

func type(_ text: String, into field: NSTextField) {
    let editor = focus(field)
    editor.insertText(text, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
    check(editor.string == text, "the native editor did not receive the test draft")
}

func finish() {
    check(window.makeFirstResponder(nil), "the native editor would not resign")
}

func writes() -> [[String: Any]] {
    let url = folder.appendingPathComponent("writes.jsonl")
    guard FileManager.default.fileExists(atPath: url.path) else { return [] }
    return try! String(contentsOf: url, encoding: .utf8).split(separator: "\n").map {
        try JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any]
    }
}

wait("the Values inputs were not mounted") {
    field(goldLabel)?.stringValue == "7" && field(currentLabel)?.stringValue == "42"
        && field(malaiseLabel) != nil
}
wait("maximum health is not a static observed value") {
    model.liveValue("maxLife") == 100 && namedNativeControl(host, role: "AXStaticText", name: maximumLabel) != nil
}
check(field(maximumLabel)?.isEditable != true, "maximum health is editable")
check(model.liveValue("heroInfection") == nil && field(malaiseLabel)?.isEnabled == false
        && field(malaiseLabel)?.stringValue == "",
      "absent Malaise rendered as an available numeric value")
wait("live run counters did not render as observed, read-only values") {
    field(fragmentsLabel)?.stringValue == "3" && field(fragmentsLabel)?.isEnabled == false
        && field(bossCellsLabel)?.stringValue == "2" && field(bossCellsLabel)?.isEnabled == false
}
wait("main weapon ammunition did not render as separate read-only magazines") {
    field(primaryAmmo)?.stringValue == "0 / 6" && field(primaryAmmo)?.isEnabled == false
        && field(secondaryAmmo)?.stringValue == "3 / 4" && field(secondaryAmmo)?.isEnabled == false
}
check(model.workbenchUnavailableReason(DeadCellsPlannedFunctions.ammo) == nil,
      "search still treats the observed ammunition as unavailable")
check(model.workbenchUnavailableReason(DeadCellsPlannedFunctions.scrollFragments) == nil
        && model.workbenchUnavailableReason(DeadCellsPlannedFunctions.activeBossCells) == nil,
      "search still treats the observed run counters as unavailable")
_ = focus(field(goldLabel)!)
finish()
check(writes().isEmpty, "an unchanged Gold edit sent a write")

type("25", into: field(goldLabel)!)
finish()
wait("Gold commit did not send one write") { writes().count == 1 }
check(writes()[0]["field"] as? String == "money" && writes()[0]["value"] as? Int == 25,
      "Gold used the wrong command parameters")
check(model.liveValue("money") == 7 && field(goldLabel)?.stringValue == "7",
      "Gold appeared applied ahead of game readback")
try Data().write(to: folder.appendingPathComponent("reply"))
wait("Gold readback never reached the field") {
    model.liveValue("money") == 25 && !model.busy && field(goldLabel)?.stringValue == "25"
}

wait("Blueprint chance is missing from the expanded Values") { blueprintField()?.stringValue == "20" }
type("50", into: blueprintField()!)
finish()
wait("Blueprint request did not settle") { writes().count == 2 && !model.busy }
check(writes()[1]["field"] as? String == "blueprintDropChance" && writes()[1]["value"] as? Int == 50,
      "Blueprint chance wrote a different field or value")
check(model.blueprintDropChance == 20 && blueprintField()?.stringValue == "20",
      "Blueprint chance retained an unacknowledged edit")

type("999", into: field(goldLabel)!)
let nextRun = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("next-run.json")))
model.applyBackendPayload(["live": nextRun])
wait("a new run inherited the old Gold draft") {
    field(goldLabel)?.stringValue == "88" && field(goldLabel)?.currentEditor() == nil
        && field(fragmentsLabel)?.stringValue == "0" && field(bossCellsLabel)?.stringValue == "0"
        && field(primaryAmmo)?.stringValue == "2 / 6" && field(secondaryAmmo)?.stringValue == ""
}
finish()
check(writes().count == 2, "changing runs dispatched the abandoned Gold draft")

// The equipment section renders loaded wardrobe options from its current
// observation; a read refresh alone must not close a still-attested picker.
let wardrobeHost = NSHostingView(rootView: DeadCellsEquipmentSection(model: model)
    .environmentObject(localization).trainerTheme(.standard))
window.contentView = wardrobeHost
let wardrobeBase = nextRun as! [String: Any]
let wardrobeNames = [
    "outfit": ["SkinBase": "Default Outfit", "SkinRed": "Red Outfit"],
    "head": ["BaseFlame": "Classic Head", "BobbyFlame": "Bobby Head"],
]
func wardrobeView(_ kind: String) -> NSPopUpButton? {
    func popups(_ view: NSView) -> [NSPopUpButton] {
        (view as? NSPopUpButton).map { [$0] } ?? view.subviews.flatMap(popups)
    }
    wardrobeHost.layoutSubtreeIfNeeded()
    let component = kind == "outfit" ? "Outfit" : "Head"
    return popups(wardrobeHost).first { $0.identifier?.rawValue == "deadcells.wear\(component).choice" }
}
func wardrobeStatus(_ kind: String, menu: Int, outfit: String = "SkinBase", head: String = "BaseFlame",
                    profile: Int = 41) -> [String: Any] {
    wardrobeBase.merging([
        "wardrobeWitness": ["kind": kind, "menuID": menu, "outfitID": outfit, "headID": head],
        "permanentRunes": ["profileGeneration": profile, "grants": []]
    ]) { _, receipt in receipt }
}
func loadWardrobe(_ kind: String, _ menu: Int) -> [String: Any] {
    var state = wardrobeStatus(kind, menu: menu)
    let current = kind == "outfit" ? "SkinBase" : "BaseFlame"
    let choices = wardrobeNames[kind]!.sorted { $0.key < $1.key }.map { ["id": $0.key, "title": $0.value] }
    state["\(kind)Selection"] = [
        "menuID": menu, "currentID": current, "current": choices.first { $0["id"] == current }!, "choices": choices
    ]
    model.applyBackendPayload(["live": state])
    return wardrobeStatus(kind, menu: menu)
}
for (kind, nativeChoice) in [("outfit", "Red Outfit"), ("head", "Bobby Head")] {
    let status = loadWardrobe(kind, 61)
    wait("the native \(kind) popup did not display the explicitly loaded choice") {
        wardrobeView(kind)?.itemTitles.contains(nativeChoice) == true
    }
    let statusRead = folder.appendingPathComponent("wardrobe-status-read")
    if FileManager.default.fileExists(atPath: statusRead.path) {
        try FileManager.default.removeItem(at: statusRead)
    }
    try JSONSerialization.data(withJSONObject: status).write(to: folder.appendingPathComponent("wardrobe-status.json"))
    model.refreshFromHost()
    wait("ordinary refresh did not consume the new native status") {
        FileManager.default.fileExists(atPath: statusRead.path) && !model.busy
    }
    check(wardrobeView(kind)?.itemTitles.contains(nativeChoice) == true,
          "\(kind) lost loaded choices after a successful refresh of the exact same selector")
    let mismatches: [[String: Any]] = [
        wardrobeBase,
        wardrobeStatus(kind, menu: 62),
        wardrobeStatus(kind == "head" ? "outfit" : "head", menu: 61),
        wardrobeStatus(kind, menu: 61, outfit: "SkinRed"),
        wardrobeStatus(kind, menu: 61, head: "BobbyFlame"),
        wardrobeStatus(kind, menu: 61, profile: 42),
        status.merging(["runId": 14]) { _, new in new },
        status.merging(["phase": "stale"]) { _, new in new },
    ]
    for mismatch in mismatches {
        _ = loadWardrobe(kind, 61)
        model.applyBackendPayload(["live": mismatch])
        wait("\(kind) kept choices after the native selector or its owner changed") {
            wardrobeView(kind)?.itemTitles.contains(nativeChoice) == false
        }
        model.applyBackendPayload(["live": status])
        RunLoop.current.run(until: Date().addingTimeInterval(0.025))
        check(wardrobeView(kind)?.itemTitles.contains(nativeChoice) == false,
              "\(kind) repopulated discards without another read")
    }
}
_ = loadWardrobe("head", 63)
model.wearWardrobeChoice("BobbyFlame", kind: .head)
check(model.wardrobeSelection(for: .head) == nil, "the Head wear dispatch retained old choices")
wait("the Head wear request did not settle") { !model.busy }
_ = loadWardrobe("outfit", 64)
model.disconnectFromHost()
check(model.wardrobeSelection(for: .outfit) == nil, "detach retained the old Outfit choices")
wait("the detach request did not settle") { !model.busy }
print("deadcells_live_values_ui_ok")
"""


def main() -> None:
    with tempfile.TemporaryDirectory(prefix="mgt-deadcells-live-values-") as directory:
        folder = Path(directory).resolve()
        home = folder / "home"
        home.mkdir()
        module = json.loads((ROOT / "Modules/deadcells/module.json").read_text())
        worker = folder / "worker.py"
        worker.write_text(WORKER.replace("__MODULE_PROTOCOL__", str(module["protocolVersion"])))
        rows = {"life": 42, "maxLife": 100, "lifeLock": False, "money": 7, "gameTimeS": 128.5, "blueprintDropChance": 20}
        for filename, run_id, money in (("run.json", 12, 7), ("next-run.json", 13, 88)):
            state = {
                "phase": "ready", "pid": 4242, "runId": run_id,
                "ammunition": {"weapon1": {"current": 0, "capacity": 6}, "weapon2": {"current": 3, "capacity": 4}}
                if run_id == 12 else {"weapon1": {"current": 2, "capacity": 6}},
                "rows": [{"id": field, "value": value} for field, value in (rows | {
                    "money": money, "scrollFragments": 3 if run_id == 12 else 0,
                    "activeBossCells": 2 if run_id == 12 else 0,
                }).items()],
            }
            (folder / filename).write_text(json.dumps(state))
        swift = folder / "LiveValues.swift"
        swift.write_text("import AppKit\nimport SwiftUI\n" + main_actor_entrypoint(JOURNEY))
        binary = folder / "live-values"
        compile_swift_test(
            games=("deadcells",), output=binary, cwd=folder, harness_sources=[
                ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
                ROOT / "tests/fixtures/swift/NativeAccessibility.swift",
                swift,
            ],
        )
        result = launch_fixture(
            [str(binary), FixtureWorker(sys.executable), str(worker), str(folder)],
            journey="deadcells.live_values_ui", provisional=True, cwd=folder,
            env={**os.environ, "HOME": str(home), "CFFIXED_USER_HOME": str(home), "TMPDIR": str(folder),
                 "PYTHONDONTWRITEBYTECODE": "1"},
            diagnostics=[folder / "trainer.log", folder / "writes.jsonl"], text=True, capture_output=True,
        )
        assert result.returncode == 0 and "deadcells_live_values_ui_ok" in result.stdout, (result.stdout, result.stderr)
    print("deadcells_live_values_ui_test_ok")


if __name__ == "__main__":
    main()
