"""Exercise the actual Dead Cells Values inputs and scoped write receipt."""
import json
import os
from pathlib import Path
import sys
import tempfile

MGT_PLATFORM = "macos"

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
    if request["command"] == "item_description_catalog":
        assert request["params"] == {}
        with (folder / "description-reads").open("a") as trace:
            trace.write("catalog\n")
        descriptions = {
            "new": {"en": "Mutation effect.\n\nSecond paragraph.", "zh-CN": "变异效果。\n\n第二段。"},
            "QuickSword": {"en": "Weapon effect.", "zh-CN": "武器效果。"},
        } if (folder / "archive-installed").exists() else {}
        print(json.dumps({
            "type": "result", "id": request["id"], "protocolVersion": 6,
            "moduleProtocolVersion": __MODULE_PROTOCOL__, "gameID": args.game, "ok": True,
            "result": {"itemDescriptions": descriptions}, "targetScope": {"kind": "independent"},
        }), flush=True)
        continue
    if request["command"] == "live_state" and (folder / "hold-refresh").exists():
        (folder / "refresh-started").touch()
        deadline = time.monotonic() + 6
        while (folder / "hold-refresh").exists() and time.monotonic() < deadline:
            time.sleep(0.005)
        assert not (folder / "hold-refresh").exists(), "Host never released the status read"
        if (folder / "swap-run").exists():
            state = json.loads((folder / "next-run.json").read_text())
            (folder / "swap-run").unlink()
        if (folder / "swap-ammo").exists():
            state["ammunition"]["weapon1"].update(token=8, current=1)
            (folder / "swap-ammo").unlink()
    fail_refresh = folder / "fail-refresh"
    if request["command"] == "live_state" and fail_refresh.exists():
        fail_refresh.unlink()
        print(json.dumps({
            "type": "result", "id": request["id"], "protocolVersion": 6,
            "moduleProtocolVersion": __MODULE_PROTOCOL__, "gameID": args.game, "ok": False,
            "error": {"code": "live_io_error", "presentation": "deadcells.live.ioError"},
            "targetScope": {"kind": "process", "pid": state["pid"]},
        }), flush=True)
        continue
    if request["command"] == "live_set":
        params = request["params"]
        with (folder / "writes.jsonl").open("a") as sink:
            sink.write(json.dumps(params) + "\n")
        deadline = time.monotonic() + 6
        while not (folder / "reply").exists() and time.monotonic() < deadline:
            time.sleep(0.005)
        assert (folder / "reply").exists(), "Host never released the Gold reply"
        if params["field"] == "ammo":
            magazine = state["ammunition"][params["slot"]]
            assert params["runId"] == state["runId"] and params["token"] == magazine["token"]
            magazine["current"] = params["value"]
        elif params["field"] not in ("blueprintDropChance", "movementSpeed"):  # Exercise the unchanged native readback.
            row = next(row for row in state["rows"] if row["id"] == params["field"])
            row["value"] = params["value"]
    if request["command"] in ("live_encounter", "live_refresh_shop", "live_restock_shop", "live_add_scroll", "live_refill_flasks"):
        with (folder / "run-requests.jsonl").open("a") as sink:
            sink.write(json.dumps(dict(request["params"], command=request["command"])) + "\n")
        state = json.loads((folder / "run-scene.json").read_text())
    if request["command"] in ("live_reforge", "live_make_legendary"):
        with (folder / "gear-requests.jsonl").open("a") as sink:
            sink.write(json.dumps(dict(request["params"], command=request["command"])) + "\n")
        state = json.loads((folder / "gear-state.json").read_text())
    if request["command"] == "live_spawn_equipment":
        (folder / "spawn-request.json").write_text(json.dumps(request["params"]))
        deadline = time.monotonic() + 6
        while not (folder / "spawn-reply.json").exists() and time.monotonic() < deadline:
            time.sleep(0.005)
        state = json.loads((folder / "spawn-reply.json").read_text())
    if request["command"] == "live_blueprint_discovery":
        params = request["params"]
        with (folder / "discovery-requests.jsonl").open("a") as sink:
            sink.write(json.dumps(params) + "\n")
        assert params["action"] == "discover" and params["runId"] == state["runId"]
        assert params["profileGeneration"] == state["permanentRunes"]["profileGeneration"]
        choices = state["blueprintDiscovery"]["choices"]
        assert any(item["id"] == params["id"] for item in choices)
        state["blueprintDiscovery"]["choices"] = [item for item in choices if item["id"] != params["id"]]
    if (folder / "profile-status.json").exists() and request["command"] == "live_state":
        state = json.loads((folder / "profile-status.json").read_text())
        (folder / "profile-status-read").touch()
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
    // The fixture starts with an already-running target. A launch event would
    // queue an extra Host refresh that can race the wardrobe refresh.
    TrainerTargetObservation(isRunning: true, launchGeneration: 0, processIdentifier: 4242)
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
let readTrace = folder.appendingPathComponent("description-reads")
func descriptionReads() -> Int {
    (try? String(contentsOf: readTrace, encoding: .utf8).split(separator: "\n").count) ?? 0
}
check(descriptionReads() == 1 && model.officialItemDescription("new", language: .en) == nil,
      "the absent archive produced a tooltip or kept reloading")
try Data().write(to: folder.appendingPathComponent("archive-installed"))
try Data().write(to: folder.appendingPathComponent("fail-refresh"))
model.refreshFromHost()
wait("failed Refresh Status did not settle") { !model.busy }
check(model.backendStatus.errorCode == "live_io_error" && descriptionReads() == 1,
      "background catalog loading erased the Refresh Status failure")
model.refreshFromHost()
wait("Refresh Status after installation did not load the mutation description") {
    !model.busy && model.officialItemDescription("new", language: .en) == "Mutation effect.\n\nSecond paragraph."
}
model.refreshFromHost()
wait("a second Refresh Status did not settle") { !model.busy }
check(descriptionReads() == 2, "Refresh Status re-read a valid catalog")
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
func blueprintField(in view: NSView) -> NSTextField? {
    view.layoutSubtreeIfNeeded()
    return fields(view).first { $0.accessibilityLabel()?.hasPrefix(blueprintTitle) == true }
}
let primaryAmmo = localization.string("deadcells.metric.ammo.primary")
let secondaryAmmo = localization.string("deadcells.metric.ammo.secondary")
let fragmentsLabel = localization.string("deadcells.field.scrollFragments")
let extraJumpsLabel = localization.string("deadcells.field.extraJumps")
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
wait("fragments must be editable while active difficulty is observed only") {
    field(fragmentsLabel)?.stringValue == "3" && field(fragmentsLabel)?.isEnabled == true
        && field(bossCellsLabel)?.stringValue == "2" && field(bossCellsLabel)?.isEnabled == false
}
wait("main weapon ammunition did not render as separate editable magazines") {
    field(primaryAmmo)?.stringValue == "0" && field(primaryAmmo)?.isEnabled == true
        && field(secondaryAmmo)?.stringValue == "3" && field(secondaryAmmo)?.isEnabled == true
}
check(model.workbenchUnavailableReason(DeadCellsWorkbench.ammo) == nil,
      "search still treats the observed ammunition as unavailable")
check(model.workbenchUnavailableReason(DeadCellsWorkbench.scrollFragments) == nil
        && model.workbenchUnavailableReason(DeadCellsWorkbench.activeBossCells) == nil,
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

check(blueprintField(in: host) == nil, "Blueprint chance is still in expanded Values")
model.numericControlsExpanded = false
let blueprintSearch = DeadCellsGameModule.workbenchSearch(model: model)!.search(blueprintTitle, localization)
    .filter { $0.id == "deadcells.search.blueprintDropChance" }
check(blueprintSearch.count == 1 && blueprintSearch[0].sectionID == DeadCellsWorkbenchSection.runActions.id
        && blueprintSearch[0].isAvailable && blueprintSearch[0].canNavigate,
      "Blueprint chance must have one available Run Actions search result")
blueprintSearch[0].onNavigate()
check(!model.numericControlsExpanded, "Blueprint search unexpectedly expanded Values")
let runHost = NSHostingView(rootView: DeadCellsRunActionsSection(model: model)
    .environmentObject(localization).trainerTheme(.standard))
window.contentView = runHost
wait("Blueprint chance is missing from Run Actions") { blueprintField(in: runHost)?.stringValue == "20" }
check(blueprintField(in: runHost)?.placeholderString == "Default", "Wrong native probability placeholder")
type("50", into: blueprintField(in: runHost)!)
finish()
wait("Blueprint request did not settle") { writes().count == 2 && !model.busy }
check(writes()[1]["field"] as? String == "blueprintDropChance" && writes()[1]["value"] as? Int == 50,
      "Blueprint chance wrote a different field or value")
check(model.dropChance("blueprintDropChance") == 20 && blueprintField(in: runHost)?.stringValue == "20",
      "Blueprint chance retained an unacknowledged edit")
for (name, percent) in [("equipmentDropChance", 80), ("extraFoodDropChance", 25), ("extraGemDropChance", 0)] {
    let title = localization.string("deadcells.field." + name)
    let matches = DeadCellsGameModule.workbenchSearch(model: model)!.search(title, localization)
        .filter { $0.id == "deadcells.search." + name }
    check(matches.count == 1 && matches[0].isAvailable && matches[0].sectionID == DeadCellsWorkbenchSection.runActions.id,
          "Incorrect Run Actions search result for " + name)
    let input = fields(runHost).first { $0.accessibilityLabel()?.hasPrefix(title) == true }!
    type(String(percent), into: input)
    finish()
    wait("Unacknowledged loot request for " + name) { !model.busy && model.dropChance(name) == percent }
}
check(writes().count == 5, "Expected a single request per loot field")
window.contentView = host
model.numericControlsExpanded = true
wait("Extra Jumps did not show the editable cap") {
    field(extraJumpsLabel)?.stringValue == "2" && field(extraJumpsLabel)?.isEditable == true
}
type("5", into: field(extraJumpsLabel)!)
finish()
wait("Extra Jumps failed to commit the configured cap") {
    model.liveValue("extraJumps") == 5 && !model.busy && field(extraJumpsLabel)?.stringValue == "5"
}
let writeCountAfterJumps = writes().count
check(writeCountAfterJumps == 6, "Expected one Extra Jumps write")
wait("Values did not remount") { field(goldLabel)?.stringValue == "25" }

// The Health shortcut and the Common Controls switch operate one effect, not an exact HP lock.
let common = NSHostingView(rootView: DeadCellsCommonControlsSection(model: model)
    .environmentObject(localization).trainerTheme(.standard))
let healthEffect = "Keep Health Full"
func healthSwitch(_ view: NSView) -> NativeAccessibilityControl? {
    view.layoutSubtreeIfNeeded()
    return namedNativeControl(view, role: "AXCheckBox", name: healthEffect)
}
func checkHealthAction(_ view: NSView, enabled: Bool) throws {
    window.contentView = view
    wait("missing Keep Health Full control") { healthSwitch(view)?.enabled == true }
    let before = writes().count
    let receipt = folder.appendingPathComponent("reply")
    try FileManager.default.removeItem(at: receipt)
    check(healthSwitch(view)?.press() == true, "Keep Health Full was not actionable")
    wait("missing lifeLock request") { writes().count == before + 1 }
    check(writes().last?["field"] as? String == "lifeLock" && writes().last?["value"] as? Bool == enabled,
          "Keep Health Full dispatched the wrong change")
    check(model.infiniteHealthEnabled != enabled && model.featurePresentation(DeadCellsCheats.infiniteHealth).active != enabled,
          "Keep Health Full appeared active before acknowledgement")
    try Data().write(to: receipt)
    wait("Keep Health Full acknowledgement did not reach both entrances") {
        !model.busy && model.infiniteHealthEnabled == enabled
            && model.featurePresentation(DeadCellsCheats.infiniteHealth).active == enabled
    }
    check(writes().count == before + 1, "Keep Health Full dispatched twice")
}
try checkHealthAction(host, enabled: true)
let beforeHealthEdit = writes().count
type("51", into: field(currentLabel)!)
finish()
wait("current HP edit did not settle independently") {
    !model.busy && model.liveValue("life") == 51 && writes().count == beforeHealthEdit + 1
}
check(writes().last?["field"] as? String == "life" && model.infiniteHealthEnabled,
      "editing HP toggled Keep Health Full")
try checkHealthAction(common, enabled: false)
try checkHealthAction(common, enabled: true)
try checkHealthAction(host, enabled: false)

for (label, requested) in [(localization.string("deadcells.stat.brutality"), "12"),
                           (localization.string("deadcells.stat.tactics"), "3"),
                           (localization.string("deadcells.stat.survival"), "5"),
                           (fragmentsLabel, "2"), (localization.string("deadcells.metric.levelTime"), "9.5"),
                           (primaryAmmo, "4"), (secondaryAmmo, "0")] {
    let previous = writes().count
    guard let editor = field(label), editor.isEditable && editor.isEnabled else { fatalError("disabled: " + label) }
    type(requested, into: editor)
    finish()
    wait("missing observed edit for " + label) {
        !model.busy && writes().count == previous + 1 && field(label)?.stringValue == requested
    }
}
let invalidValue = localization.string("deadcells.error.invalidValue")
for (label, rejected, observed) in [(fragmentsLabel, "4", "2"), (primaryAmmo, "7", "4")] {
    let count = writes().count
    type(rejected, into: field(label)!)
    finish()
    _ = focus(field(label)!)
    finish()
    check(field(label)?.stringValue == rejected && field(label)?.accessibilityHelp() == invalidValue
          && writes().count == count, "unchanged blur discarded a rejected draft or submitted it: " + label)
    type(observed, into: field(label)!)
    finish()
    check(field(label)?.accessibilityHelp() != invalidValue && writes().count == count,
          "correcting to the observed value should clear the rejection without writing: " + label)
}
let hold = folder.appendingPathComponent("hold-refresh")
let started = folder.appendingPathComponent("refresh-started")
func commitDuringRefresh(_ value: String, _ label: String) throws {
    try Data().write(to: hold)
    type(value, into: field(label)!)
    model.refreshFromHost()
    wait("worker did not hold the read for " + label) { model.busy && FileManager.default.fileExists(atPath: started.path) }
    finish()
    try FileManager.default.removeItem(at: started)
}
let beforeRefreshEdits = writes().count
try commitDuringRefresh("1", fragmentsLabel)
try FileManager.default.removeItem(at: hold)
wait("Refresh dropped the committed fragments") {
    !model.busy && field(fragmentsLabel)?.stringValue == "1" && writes().count == beforeRefreshEdits + 1
}
try commitDuringRefresh("5", primaryAmmo)
try FileManager.default.removeItem(at: hold)
wait("Refresh dropped the committed ammunition") {
    !model.busy && field(primaryAmmo)?.stringValue == "5" && writes().count == beforeRefreshEdits + 2
}
try Data().write(to: folder.appendingPathComponent("swap-ammo"))
try commitDuringRefresh("3", primaryAmmo)
try FileManager.default.removeItem(at: hold)
wait("Refresh did not replace the magazine") { !model.busy && field(primaryAmmo)?.stringValue == "1" }
check(writes().count == beforeRefreshEdits + 2, "a replacement magazine inherited its predecessor's edit")
let cellsMultiplierLabel = localization.string("deadcells.field.cellsMultiplier")
try commitDuringRefresh("5", cellsMultiplierLabel)
try FileManager.default.removeItem(at: hold)
wait("Refresh dropped the committed Cells multiplier") {
    !model.busy && model.cellsMultiplier == 5 && writes().count == beforeRefreshEdits + 3
}
let writeCountBeforeMultipliers = writes().count
// Keep the submitted multiplier visible while an old observation is in
// flight. An invalid draft must never put the error on a valid readback.
let damageLabel = localization.string("deadcells.feature.damageMultiplier")
let speedLabel = localization.string("deadcells.feature.movementSpeed")
let rangeError = localization.string("deadcells.error.damageMultiplierRange")
let gate = folder.appendingPathComponent("reply")
wait("Damage Multiplier did not mount") { field(damageLabel)?.stringValue == "2.0" }
try FileManager.default.removeItem(at: gate)
type("3.0", into: field(damageLabel)!)
finish()
wait("3.0x did not reach the worker") { writes().count == writeCountBeforeMultipliers + 1 }
check(field(damageLabel)?.stringValue == "3.0" && model.liveValue("damageMultiplier") == 2,
      "the field snapped back while waiting for a multiplier receipt")
try Data().write(to: gate)
wait("3.0x did not settle") { !model.busy && model.liveValue("damageMultiplier") == 3 }
type("3.1", into: field(damageLabel)!)
finish()
check(field(damageLabel)?.stringValue == "3.1" && field(damageLabel)?.accessibilityHelp() == rangeError,
      "the invalid outline was placed on the valid 3.0 readback")
_ = focus(field(damageLabel)!)
finish()
check(field(damageLabel)?.stringValue == "3.1" && writes().count == writeCountBeforeMultipliers + 1,
      "an unchanged rejected draft was dismissed or submitted")
type("３.０×", into: field(damageLabel)!)
finish()
check(field(damageLabel)?.stringValue == "3.0" && field(damageLabel)?.accessibilityHelp() != rangeError
      && writes().count == writeCountBeforeMultipliers + 1, "a corrected upper bound stayed invalid or wrote twice")
try commitDuringRefresh("0,25", damageLabel)
check(field(damageLabel)?.stringValue == "0.25", "a status refresh dropped the committed edit")
try FileManager.default.removeItem(at: hold)
wait("lower endpoint failed") { !model.busy && model.liveValue("damageMultiplier") == 0.25 }
type("1.5", into: field(speedLabel)!)
finish()
wait("an unchanged native receipt left a pending multiplier visible") {
    !model.busy && field(speedLabel)?.stringValue == "1.0"
}
let writeCountAfterEdits = writes().count
check(writeCountAfterEdits == writeCountBeforeMultipliers + 3, "unexpected multiplier edits")

let mutationSearch = DeadCellsGameModule.workbenchSearch(model: model)!
func checkMutations(_ available: Bool) {
    let results = mutationSearch.search("", localization)
    for (id, issue) in [("removeMutation", model.mutationRemovalIssue), ("acquireMutation", model.mutationAdditionIssue)] {
        let item = results.first { $0.id == "deadcells.search." + id }!
        check(item.isAvailable == available && (issue == nil) == available, "Wrong availability for \(id)")
        check(item.unavailableReason == issue.map { localization.string($0) }, "Wrong reason for \(id)")
    }
}
checkMutations(false)
model.selectedMutationToRemove = "missing"
model.selectedMutationToAdd = "owned"
checkMutations(false)
model.selectedMutationToRemove = "owned"
model.selectedMutationToAdd = "new"
checkMutations(true)

func holdGoldRead(_ draft: String) throws {
    wait("Gold did not become editable") { !model.busy && field(goldLabel)?.isEnabled == true }
    try? FileManager.default.removeItem(at: started)
    try Data().write(to: hold)
    type(draft, into: field(goldLabel)!)
    model.refreshFromHost()
    wait("the worker never started the held read") {
        model.busy && FileManager.default.fileExists(atPath: started.path)
    }
    wait("a status read never disabled the other live fields") { field(currentLabel)?.isEnabled == false }
    check(field(goldLabel)?.currentEditor()?.string == draft, "an outstanding read retired the focused editor")
}
try holdGoldRead("123")
model.setLiveValue("money", value: 321)
try FileManager.default.removeItem(at: hold)
wait("same-run refresh did not settle") { !model.busy }
check(field(goldLabel)?.currentEditor()?.string == "123", "refresh replaced a focused Gold draft")
checkMutations(true)
(field(goldLabel)?.currentEditor() as? NSTextView)?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
finish()
wait("cancelling Gold did not restore its observed text") { field(goldLabel)?.stringValue == "25" }
check(writes().count == writeCountAfterEdits, "cancelling Gold wrote to the worker")

// Hold the read and then the write receipt separately. Neither the field
// nor the model may promote a completed draft into an observation.
for (value, useReturn) in [(123, false), (25, true)] {
    let before = writes().count
    let observed = model.liveValue("money")!
    let original = field(goldLabel)!.stringValue
    try FileManager.default.removeItem(at: gate)
    try holdGoldRead(String(value))
    if useReturn {
        (field(goldLabel)?.currentEditor() as? NSTextView)?.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    } else {
        finish()
    }
    check(field(goldLabel)?.currentEditor() == nil && field(goldLabel)?.stringValue == original
            && model.liveValue("money") == observed && writes().count == before,
          "Gold committed or appeared applied during the held read")
    try FileManager.default.removeItem(at: hold)
    wait("the completed Gold edit did not follow the held read") { writes().count == before + 1 }
    check(writes().last?["field"] as? String == "money" && writes().last?["value"] as? Int == value
            && model.busy && model.liveValue("money") == observed && field(goldLabel)?.stringValue == original,
          "the held edit sent the wrong value or appeared applied ahead of its receipt")
    try Data().write(to: gate)
    wait("the deferred Gold receipt did not settle") {
        !model.busy && model.liveValue("money") == Double(value)
            && field(goldLabel)?.stringValue == String(value) && field(goldLabel)?.isEnabled == true
    }
    check(writes().count == before + 1, "one edit dispatched multiple writes")
}
let afterGold = writeCountAfterEdits + 2
for action in ["unchanged", "escape", "failed read"] {
    try holdGoldRead(action == "unchanged" ? "25" : "777")
    if action == "escape" {
        (field(goldLabel)?.currentEditor() as? NSTextView)?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    } else if action == "failed read" {
        try Data().write(to: folder.appendingPathComponent("fail-refresh"))
    }
    finish()
    try FileManager.default.removeItem(at: hold)
    wait("the cancelled or refused edit did not settle") { !model.busy && field(goldLabel)?.isEnabled == true }
    check(writes().count == afterGold && model.liveValue("money") == 25 && field(goldLabel)?.stringValue == "25",
          "unchanged, cancelled or unverified Gold reached the worker")
}
check(model.backendStatus.errorCode == "live_io_error"
        && context.feedback.notice?.text.key == "host.input.refreshNotApplied", "missing edit refusal feedback")
model.refreshFromHost()
wait("recovery read did not settle") { !model.busy }
check(writes().count == afterGold, "a later read retried the refused Gold edit")

let oldProfile = model.editGeneration
let composing = focus(field(goldLabel)!)
composing.setMarkedText("555", selectedRange: NSRange(location: 3, length: 0),
                        replacementRange: NSRange(location: 0, length: (composing.string as NSString).length))
check(composing.hasMarkedText(), "fixture did not start IME composition")
model.loadProfile("fixture")
wait("profile replacement kept the previous Gold editor") {
    model.editGeneration != oldProfile && !model.busy && field(goldLabel)?.currentEditor() == nil
        && field(goldLabel)?.stringValue == "25"
}
checkMutations(true)
check(writes().count == afterGold, "profile replacement committed marked input")

let nextRun = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("next-run.json")))
try holdGoldRead("456")
finish()
model.applyBackendPayload(["live": nextRun])
check(model.liveValue("money") == 88, "the replacement run was not observed")
try FileManager.default.removeItem(at: hold)
wait("the old run did not settle") { !model.busy && field(goldLabel)?.stringValue == "25" }
check(writes().count == afterGold, "a completed edit crossed a run change and return")

type("999", into: field(goldLabel)!)
model.applyBackendPayload(["live": nextRun])
checkMutations(false)
wait("a new run inherited the old Gold draft") {
    field(goldLabel)?.stringValue == "88" && field(goldLabel)?.currentEditor() == nil
        && field(fragmentsLabel)?.stringValue == "0" && field(bossCellsLabel)?.stringValue == "0"
        && field(primaryAmmo)?.stringValue == "2" && field(secondaryAmmo)?.stringValue == ""
}
finish()
check(writes().count == afterGold, "changing runs dispatched the abandoned Gold draft")

// A process can start a new run without a PID change while Return is in flight.
let oldRun = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("run.json")))
model.applyBackendPayload(["live": oldRun])
wait("the previous run did not mount") { field(damageLabel)?.stringValue == "2.0" && field(goldLabel)?.stringValue == "7" }
try FileManager.default.removeItem(at: started)
try Data().write(to: folder.appendingPathComponent("swap-run"))
try commitDuringRefresh("2.7", damageLabel)
check(field(damageLabel)?.stringValue == "2.7", "pending damage edit was not visible")
try FileManager.default.removeItem(at: hold)
wait("worker did not switch runs") { !model.busy && model.live?.runId == 13 }
check(writes().count == afterGold && model.liveValue("damageMultiplier") == 2,
      "the new run inherited a multiplier submitted during Refresh")

func popup(in root: NSView, _ identifier: String) -> NSPopUpButton? {
    func popups(_ view: NSView) -> [NSPopUpButton] {
        (view as? NSPopUpButton).map { [$0] } ?? view.subviews.flatMap(popups)
    }
    root.layoutSubtreeIfNeeded()
    return popups(root).first { $0.identifier?.rawValue == identifier }
}

// AppKit can deliver a menu action after the view has updated. Keep the old
// target alive so this exercises its callback, not just menu teardown.
func retainedChoice(_ menu: NSPopUpButton, _ id: String) -> () -> Void {
    guard let item = menu.itemArray.first(where: { $0.representedObject as? String == id }),
          item.isEnabled, let action = item.action, let target = item.target else { fatalError("missing menu action") }
    return { check(NSApp.sendAction(action, to: target, from: item), "menu callback was not delivered") }
}

// Within one run an acquired mutation moves from the add menu to the
// remove menu. A late action must not resurrect either retired selection.
let mutationsHost = NSHostingView(rootView: DeadCellsMutationsSection(model: model)
    .environmentObject(localization).trainerTheme(.standard))
window.contentView = mutationsHost
let removeID = "deadcells.removeMutation.mutation"
let addID = "deadcells.acquireMutation.second"
wait("missing mutation menus") {
    popup(in: mutationsHost, removeID) != nil && popup(in: mutationsHost, addID) != nil
}
func choiceHelp(_ menu: NSPopUpButton?, _ id: String) -> String? {
    menu?.itemArray.first { $0.representedObject as? String == id }?.accessibilityHelp()
}
wait("the native mutation menu never received its official English text") {
    choiceHelp(popup(in: mutationsHost, addID), "new") == "Mutation effect.\n\nSecond paragraph."
}
check(choiceHelp(popup(in: mutationsHost, removeID), "owned") == nil,
      "a choice with no official description borrowed another choice's help")
check(popup(in: mutationsHost, addID)?.itemTitles.contains("New") == true,
      "the official description changed the visible title")
localization.language = .zhCN
wait("the openable mutation menu did not switch the exact leaf to Chinese") {
    choiceHelp(popup(in: mutationsHost, addID), "new") == "变异效果。\n\n第二段。"
}
localization.language = .en
let selectRemove = retainedChoice(popup(in: mutationsHost, removeID)!, "owned")
let selectAdd = retainedChoice(popup(in: mutationsHost, addID)!, "new")
selectRemove()
selectAdd()
checkMutations(true)
var swapped = nextRun as! [String: Any]
swapped["activeMutations"] = [["id": "new", "title": "New"]]
model.applyBackendPayload(["live": swapped])
selectRemove()
selectAdd()
check(model.selectedMutationToRemove == nil && model.selectedMutationToAdd == nil,
      "a late callback restored a mutation outside its current menu")
model.applyBackendPayload(["live": nextRun])
checkMutations(false)

func refreshProfile(_ status: [String: Any], after step: String) throws {
    // A mounted picker does not imply the Host can accept Refresh. A busy
    // request lane drops the gesture rather than queuing a second read.
    wait("Refresh was unavailable after \(step)") {
        let card = context.connectionStatusCard(onLaunch: model.launchActionFromHost)
        return card.backendAvailable && card.refreshEnabled && model.liveReady
            && model.unavailableReason(.liveState) == nil
    }
    let statusRead = folder.appendingPathComponent("profile-status-read")
    if FileManager.default.fileExists(atPath: statusRead.path) {
        try FileManager.default.removeItem(at: statusRead)
    }
    try JSONSerialization.data(withJSONObject: status).write(to: folder.appendingPathComponent("profile-status.json"))
    context.connectionStatusCard(onLaunch: model.launchActionFromHost).onRefresh()
    check(model.busy && model.backendStatus.operation.key == "host.refreshStatus",
          "the enabled card did not start Refresh after \(step)")
    wait("the worker did not read the profile status after \(step)") {
        FileManager.default.fileExists(atPath: statusRead.path)
    }
    wait("Refresh did not settle after \(step)") { !model.busy }
    check(model.liveReady && model.backendStatus.errorCode == nil,
          "the profile status failed after \(step)")
}

// The game supplies eligible discovery choices with every status; neither
// picker should need a separate options request before or after Refresh.
let discoveryHost = NSHostingView(rootView: DeadCellsProgressionSection(model: model)
    .environmentObject(localization).trainerTheme(.standard))
window.contentView = discoveryHost
let gearRow = "unlockBlueprint", outfitRow = "unlockOutfit"
func discoveryMenu(_ row: String) -> NSPopUpButton? {
    popup(in: discoveryHost, "deadcells.\(row).choice")
}
func discoveryButton(_ row: String) -> NativeAccessibilityControl? {
    discoveryHost.layoutSubtreeIfNeeded()
    let controls = nativeAccessibilityControls(discoveryHost)
    return controls.first { $0.identifier == "deadcells.\(row).action" }
        ?? controls.first { $0.role == "AXButton" && $0.label == localization.string("deadcells.feature.\(row)") }
}
func chosenBlueprint(_ row: String) -> String? {
    discoveryMenu(row)?.accessibilityValue() as? String
}
let discoveryChoices = [
    ["id": "Whip", "title": "Whip", "category": "gear"],
    ["id": "IceShield", "title": "Ice Shield", "category": "gear"],
    ["id": "PrisonerSkeleton", "title": "Skeleton", "category": "outfit"],
    ["id": "GuillainThief", "title": "Robber", "category": "outfit"],
]
func readDiscovery(_ choices: [[String: String]], profile: Int = 41, run: Int = 13) throws {
    var state = nextRun as! [String: Any]
    state["runId"] = run
    state["permanentRunes"] = ["profileGeneration": profile, "grants": []] as [String: Any]
    state["blueprintDiscovery"] = ["choices": choices]
    try refreshProfile(state, after: "run \(run), profile \(profile), \(choices.count) choices")
}
try readDiscovery(discoveryChoices)
wait("the two native discovery menus did not populate independently") {
    discoveryMenu(gearRow)?.itemTitles == ["Whip", "Ice Shield"]
        && discoveryMenu(outfitRow)?.itemTitles == ["Skeleton", "Robber"]
}
let selectShield = retainedChoice(discoveryMenu(gearRow)!, "IceShield")
selectShield()
retainedChoice(discoveryMenu(outfitRow)!, "GuillainThief")()
wait("the native discovery selections never changed") {
    chosenBlueprint(gearRow) == "Ice Shield" && chosenBlueprint(outfitRow) == "Robber"
}
let updatedChoices = discoveryChoices + [["id": "OilSword", "title": "Oil Sword", "category": "gear"]]
try readDiscovery(updatedChoices)
wait("Refresh discarded a valid selection or ignored a new choice") {
    chosenBlueprint(gearRow) == "Ice Shield" && chosenBlueprint(outfitRow) == "Robber"
        && discoveryMenu(gearRow)?.numberOfItems == 3 && discoveryButton(gearRow)?.enabled == true
}
check(discoveryButton(gearRow)?.press() == true, "the gear discovery action did not dispatch")
wait("gear discovery did not remove only the shield") {
    !model.busy && discoveryMenu(gearRow)?.itemTitles == ["Whip", "Oil Sword"]
        && chosenBlueprint(outfitRow) == "Robber"
}
selectShield() // A retired menu item must not leave a latent selection.
try readDiscovery(updatedChoices.filter { $0["id"] != "IceShield" })
wait("Refresh discarded the outfit before discovery") {
    chosenBlueprint(outfitRow) == "Robber" && discoveryButton(outfitRow)?.enabled == true
}
check(discoveryButton(outfitRow)?.press() == true, "the outfit discovery action did not dispatch")
wait("the outfit receipt retained the discovered outfit") {
    !model.busy && discoveryMenu(outfitRow)?.itemTitles == ["Skeleton"]
}
try readDiscovery(discoveryChoices)
wait("a removed selection came back when its ID became eligible again") {
    discoveryMenu(gearRow)?.itemTitles == ["Whip", "Ice Shield"] && chosenBlueprint(gearRow) == "Whip"
        && discoveryMenu(outfitRow)?.numberOfItems == 2 && chosenBlueprint(outfitRow) == "Skeleton"
}
try readDiscovery([])
check(model.liveDiscoveryChoices?.isEmpty == true, "an explicit empty list was not installed")
for row in [gearRow, outfitRow] {
    wait("\(row) did not retire an empty menu") {
        discoveryMenu(row)?.numberOfItems == 0 && discoveryMenu(row)?.isEnabled == false
    }
    wait("\(row) Discover remained actionable with no eligible choice") { discoveryButton(row)?.enabled == false }
}
try readDiscovery(discoveryChoices)
wait("the gear menu did not repopulate for the current profile") {
    discoveryMenu(gearRow)?.numberOfItems == 2 && discoveryButton(gearRow)?.enabled == true
}
let oldDiscovery = discoveryMenu(gearRow)!
let retiredDiscover = discoveryButton(gearRow)!
try readDiscovery(discoveryChoices, profile: 42)
_ = retiredDiscover.press()
selectShield()
wait("retired discovery callbacks selected an item in the new profile") {
    discoveryMenu(gearRow).map { $0 !== oldDiscovery && $0.isEnabled } == true && chosenBlueprint(gearRow) == "Whip"
}
check(!model.busy && model.progressionOwner.profile == 42, "a retired discovery control sent a request")
retainedChoice(discoveryMenu(gearRow)!, "IceShield")()
wait("the current profile could not select a shield") { chosenBlueprint(gearRow) == "Ice Shield" }
try readDiscovery(discoveryChoices, profile: 42, run: 14)
wait("a new run inherited the previous selection") { chosenBlueprint(gearRow) == "Whip" }
let discoveryLog = try String(contentsOf: folder.appendingPathComponent("discovery-requests.jsonl"), encoding: .utf8)
let discoveryRequests = try discoveryLog.split(separator: "\n").map {
    try JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any]
}
check(discoveryRequests.compactMap { $0["action"] as? String } == ["discover", "discover"]
      && discoveryRequests.compactMap { $0["id"] as? String } == ["IceShield", "GuillainThief"]
      && discoveryRequests.allSatisfy { $0["runId"] as? Int == 13 && $0["profileGeneration"] as? Int == 41 },
      "the native actions reloaded, retried or dispatched to the wrong discovery owner")

// The equipment section renders both wardrobe options from its current
// observation; a read refresh alone must not close a still-attested picker.
let wardrobeHost = NSHostingView(rootView: DeadCellsEquipmentSection(model: model)
    .environmentObject(localization).trainerTheme(.standard))
window.contentView = wardrobeHost
let wardrobeBase = nextRun as! [String: Any]
let wardrobeNames = [
    "outfit": ["SkinBase": "Default Outfit", "SkinRed": "Red Outfit"],
    "head": ["BaseFlame": "Classic Head", "BobbyFlame": "Bobby Head"],
]
func equipmentPopup(_ identifier: String) -> NSPopUpButton? {
    popup(in: wardrobeHost, identifier)
}

let slotID = "deadcells.equipment.equippedSlot"
let sword = gear("QuickSword", name: "Balanced Blade", token: 17, quality: 1)
model.applyBackendPayload(["live": wardrobeBase.merging(["equipment": [sword]]) { _, new in new }])
wait("equipped selector should show item names, not slot names or empty slots") {
    equipmentPopup(slotID)?.itemTitles == ["Balanced Blade"]
}
let oldSlot = equipmentPopup(slotID)!
let selectOldSlot = retainedChoice(oldSlot, "weapon1")
model.applyBackendPayload(["live": wardrobeBase.merging(["runId": 14]) { _, new in new }])
wait("the slot picker kept its previous run") { equipmentPopup(slotID).map { $0 !== oldSlot } == true }
selectOldSlot()
check(model.selectedEquipmentSlot == nil, "a retired slot picker selected gear in another run")
model.applyBackendPayload(["live": wardrobeBase])
func wardrobeView(_ kind: String) -> NSPopUpButton? {
    let component = kind == "outfit" ? "Outfit" : "Head"
    return equipmentPopup("deadcells.wear\(component).choice")
}
func wardrobeStatus(_ generation: Int) -> [String: Any] {
    var state = wardrobeBase
    state["permanentRunes"] = ["profileGeneration": 41, "grants": []]
    state["wardrobeWitness"] = ["generation": generation, "outfitID": "SkinBase", "headID": "BaseFlame"]
    for kind in ["outfit", "head"] {
        let current = kind == "outfit" ? "SkinBase" : "BaseFlame"
        let choices = wardrobeNames[kind]!.sorted { $0.key < $1.key }.map { ["id": $0.key, "title": $0.value] }
        state["\(kind)Selection"] = [
            "generation": generation, "currentID": current, "current": choices.first { $0["id"] == current }!,
            "choices": choices
        ]
    }
    return state
}
let status = wardrobeStatus(61)
model.applyBackendPayload(["live": status])
wait("both wardrobe pickers should populate without a manual read") {
    wardrobeView("outfit")?.itemTitles.contains("Red Outfit") == true
        && wardrobeView("head")?.itemTitles.contains("Bobby Head") == true
}
var compact = status
compact.removeValue(forKey: "outfitSelection")
compact.removeValue(forKey: "headSelection")
try refreshProfile(compact, after: "loading wardrobe choices")
for (kind, nativeChoice) in [("outfit", "Red Outfit"), ("head", "Bobby Head")] {
    check(wardrobeView(kind)?.itemTitles.contains(nativeChoice) == true, "same wearer lost its choices")
    let mismatches: [[String: Any]] = [
        wardrobeBase,
        compact.merging(["runId": 14]) { _, new in new },
        compact.merging(["phase": "stale"]) { _, new in new },
        compact.merging(["permanentRunes": ["profileGeneration": 42, "grants": []]]) { _, new in new },
        compact.merging(["wardrobeWitness": ["generation": 62, "outfitID": "SkinRed", "headID": "BaseFlame"]]) { _, new in new },
    ]
    for mismatch in mismatches {
        model.applyBackendPayload(["live": mismatch])
        wait("\(kind) kept choices after its owner changed") {
            wardrobeView(kind)?.itemTitles.contains(nativeChoice) == false
        }
        model.applyBackendPayload(["live": status])
        wait("\(kind) failed to repopulate from a fresh receipt") {
            wardrobeView(kind)?.itemTitles.contains(nativeChoice) == true
        }
    }
}
func gear(_ id: String, name: String, token: Int, quality: Int) -> [String: Any] {
    ["itemId": id, "title": name, "names": ["en": name], "token": token, "slot": "weapon1",
     "level": 7, "quality": quality, "legendary": false, "canMakeLegendary": true, "ranged": false,
     "affixes": [], "inactiveAffixes": []]
}
let initialGear = gear("QuickSword", name: "Balanced Blade", token: 17, quality: 1)
var rapidGear = gear("SonicCrossbow", name: "Sonic Carbine", token: 19, quality: 1)
rapidGear["ranged"] = true
for (slot, active) in [("weapon1", true), ("weapon2", true), ("backpack", false)] {
    rapidGear["slot"] = slot
    let rangedState = wardrobeBase.merging([
        "equipment": [rapidGear], "rows": [["id": "rapidFire", "value": true]]
    ]) { _, value in value }
    model.applyBackendPayload(["live": rangedState])
    let presentation = model.liveTogglePresentation("rapidFire")
    check(presentation.active == active && presentation.dormant != active,
          "Rapid Fire ignored the ranged tag or slot")
}
let spawnState = wardrobeBase.merging([
    "equipment": [initialGear], "encounter": ["sceneId": 37],
    "spawnChoices": [["id": "QuickSword", "title": "Balanced Blade", "category": "weapon"],
                     ["id": "WolfTrap", "title": "Wolf Trap", "category": "skill"]]
]) { _, receipt in receipt }
model.applyBackendPayload(["live": spawnState])
model.selectedEquipmentSlot = .primary
let itemPickerID = "deadcells.acquireEquipment.item"
let qualityPickerID = "deadcells.acquireEquipment.quality"
func selectPopup(_ popup: String, value: String) {
    guard let option = equipmentPopup(popup)?.itemArray.first(where: { $0.representedObject as? String == value }),
          option.isEnabled, let action = option.action else { fatalError("\(popup) missing \(value)") }
    check(NSApp.sendAction(action, to: option.target, from: option), "\(popup) action did not dispatch")
}
wait("spawn choices must include equipped gear and skills, regardless of the edited item") {
    equipmentPopup(itemPickerID)?.itemTitles == ["Balanced Blade", "Wolf Trap"]
        && choiceHelp(equipmentPopup(slotID), "weapon1") == "Weapon effect."
}
check(choiceHelp(equipmentPopup(itemPickerID), "QuickSword") == "Weapon effect.",
      "the equipment menu leaf lost the official English text")
localization.language = .zhCN
wait("the equipment menu did not switch the exact leaf to Chinese") {
    choiceHelp(equipmentPopup(itemPickerID), "QuickSword") == "武器效果。"
        && choiceHelp(equipmentPopup(slotID), "weapon1") == "武器效果。"
}
localization.language = .en
wait("the equipment menu did not switch back to English") {
    choiceHelp(equipmentPopup(itemPickerID), "QuickSword") == "Weapon effect."
}
selectPopup(itemPickerID, value: "QuickSword")
wait("the selected item tooltip did not reach the closed popup") {
    equipmentPopup(itemPickerID)?.accessibilityHelp() == "Weapon effect."
}
check(descriptionReads() == 2, "menu render and locale changes re-read the catalog")
wait("the new quality picker did not activate with exactly four ordinary grades") {
    equipmentPopup(qualityPickerID)?.isEnabled == true
        && equipmentPopup(qualityPickerID)?.itemTitles == ["Normal", "+", "++", "S"]
}
selectPopup(qualityPickerID, value: "2")
selectPopup(itemPickerID, value: "WolfTrap")
let requestPath = folder.appendingPathComponent("spawn-request.json")
check(!FileManager.default.fileExists(atPath: requestPath.path), "editing the spawn draft touched the game")
func spawnButton() -> NativeAccessibilityControl? {
    wardrobeHost.layoutSubtreeIfNeeded()
    return nativeAccessibilityControls(wardrobeHost).first { $0.identifier == "deadcells.acquireEquipment.action" }
}
model.applyBackendPayload(["live": spawnState.merging(["equipment": []]) { _, new in new }])
wait("empty inventory should still allow a ground pickup") {
    equipmentPopup(slotID)?.isEnabled == false && spawnButton()?.enabled == true
}
model.applyBackendPayload(["live": spawnState])
model.selectedEquipmentSlot = .primary
wait("Spawn lost its draft when equipment changed") { spawnButton()?.enabled == true }
check(spawnButton()?.press() == true, "the actual Spawn action did not dispatch")
wait("the spawn command never arrived") { FileManager.default.fileExists(atPath: requestPath.path) }
let spawn = try JSONSerialization.jsonObject(with: Data(contentsOf: requestPath)) as! [String: Any]
check(spawn.count == 5 && spawn["runId"] as? Int == 13 && spawn["sceneId"] as? Int == 37
        && spawn["id"] as? String == "WolfTrap" && spawn["level"] as? Int == 1 && spawn["quality"] as? Int == 2,
      "Spawn did not carry the scene and complete preset in one slot-free request")
try JSONSerialization.data(withJSONObject: spawnState)
    .write(to: folder.appendingPathComponent("spawn-reply.json"))
wait("spawning a pickup should leave the equipped gear alone") {
    model.selectedLiveEquipment?.token == 17 && model.selectedLiveEquipment?.quality == 1 && !model.busy
}
// Rampart and Barricade both localize to 壁垒. Pick by ID even when their names collide.
let shield = gear("Rampart", name: "Rampart", token: 18, quality: 1)
    .merging(["names": ["zh-CN": "壁垒"]]) { _, new in new }
let skill = gear("DiverseDeckJuggernaut", name: "Barricade", token: 18, quality: 1)
    .merging(["names": ["zh-CN": "壁垒"], "slot": "skill1"]) { _, new in new }
let gearChoices: [[String: Any]] = [
    ["id": "Rampart", "title": "Rampart", "category": "weapon", "names": ["zh-CN": "壁垒"]],
    ["id": "DiverseDeckJuggernaut", "title": "Barricade", "category": "skill", "names": ["zh-CN": "壁垒"]],
]
let collisionState = spawnState.merging(["equipment": [shield, skill], "spawnChoices": gearChoices]) { _, new in new }
model.applyBackendPayload(["live": collisionState])
localization.language = .zhCN
wait("identically named equipment needs its category in both menus") {
    equipmentPopup(itemPickerID)?.itemTitles == ["壁垒 · 技能", "壁垒 · 武器"]
        && equipmentPopup(slotID)?.itemTitles == ["壁垒 · 武器", "壁垒 · 技能"]
}
selectPopup(itemPickerID, value: "Rampart")
selectPopup(slotID, value: "skill1")
model.equipmentSearch = "Rampart"
wait("closed titles or a filtered menu lost the selected category") {
    equipmentPopup(itemPickerID)?.itemTitles == ["壁垒 · 武器"]
        && equipmentPopup(itemPickerID)?.accessibilityValue() as? String == "壁垒 · 武器"
        && equipmentPopup(slotID)?.accessibilityValue() as? String == "壁垒 · 技能"
        && model.selectedLiveEquipment?.itemId == "DiverseDeckJuggernaut"
}
model.equipmentSearch = ""
localization.language = .en
let duplicates = [shield, shield.merging(["slot": "weapon2"]) { _, new in new },
                  shield.merging(["slot": "backpack", "quality": 2]) { _, new in new }]
model.applyBackendPayload(["live": collisionState.merging(["equipment": duplicates]) { _, new in new }])
wait("distinguish repeated copies by level and quality; number only identical copies") {
    equipmentPopup(slotID)?.itemTitles == ["Rampart · Level 7 + · #1", "Rampart · Level 7 + · #2", "Rampart · Level 7 ++"]
}
selectPopup(slotID, value: "weapon2")
wait("the selected copy must stay distinguishable after closing the popup") {
    equipmentPopup(slotID)?.accessibilityValue() as? String == "Rampart · Level 7 + · #2"
        && model.selectedEquipmentSlot == .secondary
}
model.applyBackendPayload(["live": spawnState])
model.selectedEquipmentSlot = .primary
// Retain an actual AppKit button while selecting another slot with the same
// token, or replacing the item in the same slot. Only fresh presses may dispatch.
func equipmentAction(_ id: String) -> NativeAccessibilityControl? {
    wardrobeHost.layoutSubtreeIfNeeded()
    return nativeAccessibilityControls(wardrobeHost).first { $0.identifier == "deadcells.\(id).action" }
}
let secondaryShield = shield.merging(["slot": "weapon2", "token": 17]) { _, new in new }
let bothItems = spawnState.merging(["equipment": [initialGear, secondaryShield]]) { _, new in new }
let replacement = spawnState.merging(["equipment": [shield]]) { _, new in new }
var staleGearPresses: [String] = []
for (id, command) in [("reforge", "live_reforge"), ("makeLegendary", "live_make_legendary")] {
    for switchSlots in [true, false] {
        model.applyBackendPayload(["live": bothItems])
        model.selectedEquipmentSlot = .primary
        wait("missing original \(id)") {
            equipmentPopup(slotID)?.accessibilityValue() as? String == "Balanced Blade"
                && equipmentAction(id)?.enabled == true
        }
        let retired = equipmentAction(id)!
        let next = switchSlots ? bothItems : replacement
        let slot = switchSlots ? "weapon2" : "weapon1"
        try JSONSerialization.data(withJSONObject: next).write(to: folder.appendingPathComponent("gear-state.json"))
        if switchSlots { selectPopup(slotID, value: slot) }
        else { model.applyBackendPayload(["live": next]) }
        func pressRetired(_ phase: String) {
            let before = runRequests("gear-requests.jsonl").count
            _ = retired.press()
            wait("gear action did not settle") { !model.busy }
            if runRequests("gear-requests.jsonl").count != before {
                staleGearPresses.append("\(id) \(slot) \(phase)")
            }
        }
        pressRetired("before render")
        wait("missing replacement \(id)") {
            equipmentPopup(slotID)?.accessibilityValue() as? String == "Rampart"
                && equipmentAction(id)?.enabled == true
        }
        pressRetired("after render")
        let before = runRequests("gear-requests.jsonl").count
        let current = equipmentAction(id)!
        model.applyBackendPayload(["live": next.merging(["spawnChoices": []]) { _, new in new }])
        check(current.press(), "compatible refresh blocked \(id)")
        wait("missing fresh \(id)") { !model.busy && runRequests("gear-requests.jsonl").count == before + 1 }
        let request = runRequests("gear-requests.jsonl").last!
        check(request["command"] as? String == command && request["runId"] as? Int == 13
              && request["slot"] as? String == slot && request["token"] as? Int == (switchSlots ? 17 : 18),
              "fresh \(id) did not use the selected item")
    }
}
check(staleGearPresses.isEmpty, "retired gear buttons issued commands: \(staleGearPresses)")

// A destination can occur in both scenes. Its ID alone does not identify the owner.
let actionsHost = NSHostingView(rootView: DeadCellsRunActionsSection(model: model)
    .environmentObject(localization).trainerTheme(.standard))
window.contentView = actionsHost
func showScene(_ scene: Int, first: String, run: Int = 13) throws {
    let state = wardrobeBase.merging([
        "runId": run,
        "encounter": ["sceneId": scene],
        "exitChoices": [["id": first, "title": first], ["id": "Shared", "title": "Shared"]],
    ]) { _, new in new }
    try JSONSerialization.data(withJSONObject: state).write(to: folder.appendingPathComponent("run-scene.json"))
    model.applyBackendPayload(["live": state])
}
func exitMenu() -> NSPopUpButton? { popup(in: actionsHost, "deadcells.teleportToExit.exit") }
func runButton(_ id: String) -> NativeAccessibilityControl? {
    actionsHost.layoutSubtreeIfNeeded()
    return nativeAccessibilityControls(actionsHost).first { $0.identifier == "deadcells.\(id).action" }
}
func runRequests(_ file: String = "run-requests.jsonl") -> [[String: Any]] {
    let url = folder.appendingPathComponent(file)
    guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
    return text.split(separator: "\n").map {
        try! JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any]
    }
}
try showScene(10, first: "Old First")
wait("missing live exit picker or default-enabled action") {
    exitMenu()?.isEnabled == true && runButton("teleportToExit")?.enabled == true
}
check(model.selectedLiveExitID == nil && model.effectiveLiveExit?.id == "Old First",
      "the first choice did not become the default")
let originalMenu = exitMenu()!
let originalButton = runButton("teleportToExit")!
let selectOldExit = retainedChoice(originalMenu, "Shared")
selectOldExit()
try showScene(10, first: "Old First")
check(model.selectedLiveExitID == "Shared" && model.effectiveLiveExit?.id == "Shared",
      "same-scene refresh lost the explicit exit")
try showScene(11, first: "New First")
_ = originalButton.press()
selectOldExit()
wait("the exit picker kept its previous scene") { exitMenu().map { $0 !== originalMenu && $0.isEnabled } == true }
check(model.selectedLiveExitID == nil && model.effectiveLiveExit?.id == "New First"
        && model.canPerformRunAction("teleportToExit"),
      "the retired menu overrode the new scene's first exit")
check(!model.busy && runRequests().isEmpty, "a retired button sent an exit request in another scene")
model.performRunShortcut("teleportToExit")
wait("the fresh shortcut never reached the new scene") { runRequests().count == 1 && !model.busy }
check(runRequests()[0]["id"] as? String == "New First" && runRequests()[0]["sceneId"] as? Int == 11
        && runRequests()[0]["runId"] as? Int == 13,
      "the fresh shortcut ignored the new scene's default exit or owner")
retainedChoice(exitMenu()!, "Shared")()
check(model.effectiveLiveExit?.id == "Shared", "explicit selection did not override the default")
check(runButton("teleportToExit")?.press() == true, "the fresh exit button did not dispatch")
wait("the fresh button did not send the explicit exit") { runRequests().count == 2 && !model.busy }
check(runRequests()[1]["id"] as? String == "Shared" && runRequests()[1]["sceneId"] as? Int == 11,
      "the fresh button did not use the explicit selection")

// A delayed button press must not retarget a replacement scene or a new run
// reusing that scene ID. Fresh actions must still reach the current owner once.
for (id, command, scene, run) in [
    ("refreshShop", "live_refresh_shop", 12, 13),
    ("restockShop", "live_restock_shop", 13, 13),
    ("revealMap", "live_encounter", 14, 13),
    ("activateTeleporters", "live_encounter", 15, 13),
    ("addScroll", "live_add_scroll", 15, 14),
    ("refillFlasks", "live_refill_flasks", 15, 15),
] {
    wait("missing \(id) action") { runButton(id)?.enabled == true }
    let retired = runButton(id)!
    let before = runRequests().count
    try showScene(scene, first: "New First", run: run)
    _ = retired.press()
    check(!model.busy && runRequests().count == before, "\(id) crossed owners before the next render")
    wait("stale \(id) button was reused") {
        guard let fresh = runButton(id) else { return false }
        return fresh.enabled && fresh.object !== retired.object
    }
    _ = retired.press()
    check(!model.busy && runRequests().count == before, "\(id) crossed owners after the next render")
    let current = runButton(id)!
    try showScene(scene, first: "Compatible Refresh", run: run)
    check(current.press(), "\(id) could not dispatch after a same-owner refresh")
    wait("\(id) did not reach the new owner once") { !model.busy && runRequests().count == before + 1 }
    let request = runRequests().last!
    check(request["command"] as? String == command && request["runId"] as? Int == run
          && (request["sceneId"] as? Int) == (["addScroll", "refillFlasks"].contains(id) ? nil : scene), "\(id) used the wrong owner")
}

model.applyBackendPayload(["live": wardrobeStatus(63)])
model.wearWardrobeChoice("BobbyFlame", kind: .head)
check(model.wardrobeSelection(for: .head) == nil, "the Head wear dispatch retained old choices")
wait("the Head wear request did not settle") { !model.busy }
model.applyBackendPayload(["live": wardrobeStatus(64)])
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
        rows = {"life": 42, "maxLife": 100, "lifeLock": False, "money": 7, "gameTimeS": 128.5, "healings": 1,
                "brutalityTier": 11, "tacticTier": 2, "survivalTier": 3,
                "damageMultiplier": 2.0, "movementSpeed": 1.0, "cellsMultiplier": 1,
                "blueprintDropChance": 20, "equipmentDropChance": -1, "extraFoodDropChance": 0, "extraGemDropChance": 95}
        for filename, run_id, money in (("run.json", 12, 7), ("next-run.json", 13, 88)):
            state = {
                "phase": "ready", "pid": 4242, "runId": run_id,
                "activeMutations": [{"id": "owned", "title": "Owned"}],
                "mutationChoices": [{"id": "owned", "title": "Owned"}, {"id": "new", "title": "New"}],
                "ammunition": {"weapon1": {"current": 0, "capacity": 6, "token": 4}, "weapon2": {"current": 3, "capacity": 4, "token": 5}}
                if run_id == 12 else {"weapon1": {"current": 2, "capacity": 6, "token": 9}},
                "rows": [{"id": field, "value": value} for field, value in (rows | {
                    "money": money, "extraJumps": 2, "scrollFragments": 3 if run_id == 12 else 0,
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
