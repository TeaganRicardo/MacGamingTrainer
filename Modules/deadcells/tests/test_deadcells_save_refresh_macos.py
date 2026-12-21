"""Exercise Dead Cells Save Editor refresh and the management action with handwritten replies."""

import json
import os
from pathlib import Path
import sys
import tempfile

MGT_PLATFORM = "macos"
ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "tests"))
from macos_fixture_policy import FixtureWorker, launch_fixture  # noqa: E402
from swiftpm_offline_fixture import build_offline_fixture  # noqa: E402
from swift_fixture_layout import main_actor_entrypoint  # noqa: E402

WORKER = r"""
import json
from pathlib import Path
import sys
import time

home = Path.cwd()
slot1 = {"rootId": "local", "relativePath": "user_0.dat"}
slot2 = {"rootId": "local", "relativePath": "user_1.dat"}
domain = {"id": "progression", "title": "Permanent Progression"}
options = {"rootId": "local", "relativePath": "dc_options.json"}
options_domain = {"id": "options", "title": "Options"}
field = "progression.deathCells"
generation = "fixture-baseline"
opened = set()
writes = 0
assist_writes = 0
assist_fields = {
    "trapDamage": ("Trap damage", "陷阱伤害"),
    "enemyHealth": ("Enemies’ health", "敌人生命"),
    "enemyDamage": ("Enemies’ damage", "敌人伤害"),
}
assist_domains = {
    "assist": ("Saved Assist Mode", "已保存的辅助模式", 0.35, "35%"),
    "assistCurrent": ("Current Assist Mode", "当前辅助模式", 0.85, "85%"),
}


def assist_rows(domain, language):
    locale = int(language == "zh-CN")
    group = assist_domains[domain]
    return [
        {"id": f"{domain}.{field}", "baselineGeneration": generation, "domain": domain,
         "group": group[locale], "groupId": domain, "owner": group[locale], "ownerId": domain,
         "name": names[locale], "englishName": names[0], "valueType": "number",
         "value": group[2], "displayValue": group[3], "editable": True, "operations": ["set"],
         "choices": [], "constraints": {"min": 0.2, "max": 1.0}, "relativePercentBasis": field}
        for field, names in assist_fields.items()
    ]


def hold(name):
    gate = home / f"hold-{name}"
    if not gate.exists():
        return False
    gate.unlink()
    (home / f"waiting-{name}").touch()
    release = home / f"release-{name}"
    deadline = time.monotonic() + 8
    while not release.exists() and time.monotonic() < deadline:
        time.sleep(0.005)
    assert release.exists(), name
    release.unlink()
    return True


def review(*actions):
    return {"baselineGeneration": generation, "actions": actions, "count": len(actions), "effectCount": 0}


for line in sys.stdin:
    request = json.loads(line)
    command, params = request["command"], request["params"]
    module_window = (home / "module-options").exists()
    assist_window = (home / "assist-percent").exists()
    language = params.get("language", "en")
    localized_assist = [{"id": key, "title": group[int(language == "zh-CN")]}
                        for key, group in assist_domains.items()]
    if command == "save_editor_inventory":
        sources = [slot1, slot2, options] if module_window else [slot1, slot2]
        result = {"sources": sources, "targets": sources, "defaultSource": options if module_window else slot1}
    elif command == "save_editor_open":
        source = params["source"]
        if module_window:
            assert source == options and params["target"] == options, params
            workspace, initial_domain = "options", options_domain
        else:
            assert source in (slot1, slot2), params
            workspace, initial_domain = ("second" if source == slot2 else "first"), domain
            hold("open")
        opened.add(workspace)
        result = {
            "workspaceId": workspace, "baselineGeneration": generation, "sourceSHA256": "fixture-hash",
            "source": {**source, "kind": "currentFile"}, "target": params.get("target", source),
            "domains": localized_assist if assist_window else [initial_domain], "review": review(),
        }
    elif command == "save_editor_query" and assist_window:
        selected = params["domain"]
        assert opened == {"options"} and selected in assist_domains, params
        rows = assist_rows(selected, language)
        result = {"baselineGeneration": generation, "domain": selected, "domains": localized_assist,
                  "rows": rows, "total": len(rows), "offset": 0, "limit": len(rows), "nextOffset": len(rows)}
    elif command == "save_editor_query" and module_window:
        assert opened == {"options"} and params["workspaceId"] == "options" and params["domain"] == "options", params
        title = "Show the mod selection menu"
        row = {"id": "options.showModsUI", "baselineGeneration": generation, "domain": "options",
               "group": "Options", "groupId": "options", "owner": "Options", "ownerId": "options",
               "name": title, "englishName": title, "valueType": "boolean", "value": False,
               "displayValue": "false", "editable": True, "operations": ["set"], "choices": []}
        result = {"baselineGeneration": generation, "domain": "options", "domains": [options_domain],
                  "rows": [row], "total": 1, "offset": 0, "limit": 1, "nextOffset": 1}
        (home / "queried-options").touch()
    elif command == "save_editor_query":
        workspace = params["workspaceId"]
        assert workspace in opened and params["domain"] == "progression", params
        held = hold("query")
        if not held:
            hold("next")
        # A valid, distinguishable old observation. The two documents
        # deliberately reuse the same baseline string and field ID.
        value = 111 if held else (15 if workspace == "first" else 23)
        row = {
            "id": field, "baselineGeneration": generation, "domain": "progression",
            "name": "Carried cells", "englishName": "Carried cells",
            "group": domain["title"], "groupId": domain["id"], "owner": domain["title"], "ownerId": domain["id"],
            "valueType": "integer", "value": value, "displayValue": str(value), "editable": True,
            "operations": ["set"], "choices": [], "constraints": {"min": 0, "max": 99999},
        }
        result = {"baselineGeneration": generation, "domain": "progression", "domains": [domain],
                  "rows": [row], "total": 1, "offset": 0, "limit": 1, "nextOffset": 1}
    elif command == "save_editor_stage" and assist_window:
        selected, field_id = params["entryId"].split(".")
        assert params == {"workspaceId": "options", "baselineGeneration": generation,
                          "entryId": f"{selected}.{field_id}", "operation": "set",
                          "value": 0.75, "language": language}, params
        row = next(row for row in assist_rows(selected, language) if row["id"] == params["entryId"])
        result = review({"id": row["id"], "name": row["name"], "before": row["displayValue"],
                         "after": "75%", "operation": "set", "valueType": "number", "value": 0.75, "effects": []})
        assist_writes += 1
        (home / "assist-writes").write_text(str(assist_writes))
    elif command == "save_editor_unstage" and assist_window:
        result = review()
    elif command == "save_editor_stage":
        assert writes == 0, request
        assert params == {"workspaceId": "first", "baselineGeneration": generation, "entryId": field,
                          "operation": "set", "value": 77, "language": "en"}, params
        writes += 1
        result = review({"id": field, "name": "Carried cells", "before": "15", "after": "77", "operation": "set",
                         "valueType": "integer", "value": 77, "effects": []})
    elif command == "workshop_catalog" or command == "export_workshop":
        source = str(home / "sample.pak")
        assert params["source"] == source, params
        if command == "export_workshop":
            assert params["changes"] == {"shopPrices": 0.8} and params["destination"] == str(home), params
            result = {"folder": str(home / "export"), "changed": {"shopPrices": 1}}
        elif "preview" in params:
            assert params["preview"] == {"shopPrices": 0.8}, params
            result = {"sourcePath": source, "changed": {"shopPrices": 1},
                      "examples": {"shopPrices": {"before": "100", "after": "80"}}}
        else:
            result = {"sourcePath": source, "rules": [{"id": "shopPrices", "titleKey": "deadcells.mod.shopPrices",
                      "category": "resources", "kind": "number", "minimum": 0, "maximum": 5, "value": 1,
                      "percentPresentation": "discount"}]}
    elif command == "save_editor_close":
        workspace = params["workspaceId"]
        opened.remove(workspace)
        (home / f"closed-{workspace}").write_text(str(writes))
        result = {}
    else:
        raise AssertionError(request)
    print(json.dumps({"id": request["id"], "type": "result", "gameID": "deadcells", "protocolVersion": 6,
                      "moduleProtocolVersion": __MODULE_PROTOCOL__, "ok": True,
                      "result": result, "targetScope": {"kind": "independent"}}), flush=True)
"""

JOURNEY = r"""
let args = CommandLine.arguments
let home = URL(fileURLWithPath: args[3], isDirectory: true)
func marker(_ name: String) -> URL { home.appendingPathComponent(name) }
func mark(_ name: String) throws { try Data().write(to: marker(name)) }
func waiting(_ name: String) -> Bool { FileManager.default.fileExists(atPath: marker("waiting-" + name).path) }
func clearWaiting(_ name: String) throws { try FileManager.default.removeItem(at: marker("waiting-" + name)) }
func wait(_ message: String, _ condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(8)
    while !condition() && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
    precondition(condition(), message)
}

let descriptor = GameModuleDescriptor(
    id: "deadcells", displayName: "Dead Cells", targetProcessName: "Dead Cells", targetBundleIdentifier: "",
    expectedHostProtocolVersion: 6, expectedModuleProtocolVersion: Int(args[4])!,
    supportsSaveManagement: true
)
let process = BackendProcess(executableURL: URL(fileURLWithPath: args[1]), argumentsPrefix: ["-I", "-S", "-u"])
let session = TrainerBackendSession(client: BackendClient(process: process))
defer { session.stop() }
try session.start(descriptor: descriptor, backendScriptURL: URL(fileURLWithPath: args[2]),
                  applyPayload: { _ in }, resetGameState: {}, log: { print($0) })

// DeadCellsModel.makeSettingsEditor uses this shared production model.
let model = TrainerSaveEditorModel(session: session)
let field = "progression.deathCells"
func shows(_ text: String) -> Bool { model.rows.map(\.id) == [field] && model.rows.first?.displayValue == text }
model.open(language: .en)
wait("first slot open") { !model.busy && !model.queryLoading && model.workspaceID == "first" && shows("15") }
let generation = model.baselineGeneration!
var staged = false
model.stage(field, operation: "set", value: 77, workspace: "first", baseline: generation) { staged = $0 }
wait("77 staged without applying") { staged && !model.queryLoading && model.canApply }
let draft = model.review
precondition(draft.count == 1 && draft.actions.first?.after == "77")

// Gate the next request too, so the assertion is made after delivery of the
// old reply and before the current reply. No wall-clock sleep orders replies.
try mark("hold-query")
model.query()
wait("first refresh reached the worker") { waiting("query") }
model.query()
try mark("hold-next")
try mark("release-query")
wait("fresh query followed the released old response") { waiting("next") }
precondition(shows("15") && model.queryLoading && model.review == draft && model.failures.isEmpty,
             "late refresh replaced a row, ended the current query, or lost the draft")
try mark("release-next")
wait("fresh query finished") { !model.queryLoading && shows("15") }
precondition(model.review == draft)
try clearWaiting("query")

// Switching source retires pending responses as soon as the new read is sent.
// Keep the old source and draft until the read is confirmed, then replace both.
try mark("hold-query")
model.query()
wait("old source query reached the worker") { waiting("query") }
model.selectedSourceID = "local/user_1.dat"
try mark("hold-open")
model.openSelection()
try mark("release-query")
wait("replacement read was sent after the old reply") { waiting("open") }
precondition(model.source?.id == "local/user_0.dat" && shows("15") && model.review == draft,
             "retired refresh leaked while replacement source was loading")
try mark("release-open")
wait("replacement slot opened") { !model.busy && !model.queryLoading && model.workspaceID == "second" && shows("23") }
precondition(model.source?.id == "local/user_1.dat" && model.review.count == 0 && !model.canApply)
precondition(model.baselineGeneration == generation && model.failures.isEmpty)

var retiredAccepted: Bool?
model.stage(field, operation: "set", value: 99, workspace: "first", baseline: generation) { retiredAccepted = $0 }
precondition(retiredAccepted == false && model.review.count == 0 && shows("23"),
             "a retired field mutation was accepted against the replacement slot")
model.close()
wait("both workspaces closed; one stage and no Apply") {
    ["first", "second"].allSatisfy { (try? String(contentsOf: marker("closed-" + $0), encoding: .utf8)) == "1" }
}
print("Dead Cells Save refresh: draft preserved, retired page ignored, replacement slot owns the shared field")

// Invoke the actual module action with the fake peer only. No target monitor
// or live/game worker is constructed. The distinct module title also verifies
// that the mounted view resolves the Dead Cells title key, not the Core one.
NSApplication.shared.setActivationPolicy(.accessory)
enableNativeAccessibility()
try mark("module-options")
let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
localization.language = .en
let titleKey = "deadcells.saveEditor.title"
let moduleTitle = DeadCellsGameModule.presentationText(key: titleKey, arguments: [], language: .en)
precondition(moduleTitle != titleKey)
let expectedTitle = "Fixture " + moduleTitle
precondition(localization.registerModulePresentation(prefix: DeadCellsGameModule.presentationKeyPrefix) { key, args, language in
    let translated = DeadCellsGameModule.presentationText(key: key, arguments: args, language: language)
    return key == titleKey ? "Fixture " + translated : translated
})
let services = TrainerModuleServices(
    descriptor: descriptor, session: session, logSink: TrainerLogSink(url: marker("module.log")),
    targetObservation: TrainerTargetObservation(isRunning: false, launchGeneration: 0)
)
let gameModel = DeadCellsModel(services: services, defaults: InMemoryDefaults())
let windows = TrainerToolWindowStore()
defer { windows.closeAll() }
let actions = windows.actions(localization: localization, theme: .standard)
wait("the fake Save Editor peer became available") { gameModel.hostActionsEnabled }
let saveEditor = DeadCellsGameModule.makeManagementCatalog(model: gameModel, localization: localization,
                                                           toolWindows: actions)?.saveEditor
precondition(saveEditor?.id == "saveEditor" && saveEditor?.isEnabled == true)
saveEditor!.perform()
wait("Dead Cells management callback opened the module editor with the default native option row") {
    guard let window = NSApp.windows.first(where: { $0.title == expectedTitle }),
          let content = window.contentView else { return false }
    content.layoutSubtreeIfNeeded()
    let text = nativeAccessibilityControls(content).compactMap(\.text)
    return text.contains(expectedTitle) && text.contains("Show the mod selection menu")
        && FileManager.default.fileExists(atPath: marker("queried-options").path)
}
windows.closeAll()
wait("the native settings document was closed without another write") {
    !session.currentStatus.busy && (try? String(contentsOf: marker("closed-options"), encoding: .utf8)) == "1"
}
print("Dead Cells management callback: module Save Editor rendered the default dc_options.json option")
verifyLoadedWorkshop(gameModel, localization: localization, home: home)

// The real Dead Cells provider separately verifies all six persisted round trips.
// Mount the same shared editor with representative provider rows and check AX,
// localized validation, exactly one staged factor and undo without writing a save.
try mark("assist-percent")
func assistWrites() -> Int {
    (try? String(contentsOf: marker("assist-writes"), encoding: .utf8)).flatMap(Int.init) ?? 0
}
for language in [TrainerPresentationLanguage.en, .zhCN] {
    localization.language = language
    let assist = TrainerSaveEditorModel(session: session)
    let window = windows.open(id: "deadcells-assist-percent", title: "Assist", localization: localization, theme: .standard) {
        TrainerToolWindowContent(canClose: { !assist.busy }, onClose: assist.close) {
            TrainerSaveEditorView(model: assist)
        }
    }
    guard let root = window.contentView else { preconditionFailure("missing native Assist content") }
    wait("Assist editor opened") { assist.workspaceID == "options" && !assist.busy && !assist.queryLoading }
    for (domain, initial) in [("assist", "35%"), ("assistCurrent", "85%")] {
        assist.selectDomain(domain)
        wait("Assist domain changed") { !assist.busy && !assist.queryLoading && assist.rows.count == 3
            && assist.rows.allSatisfy { $0.domain == domain } }
        for (key, english, chinese) in [("trapDamage", "Trap damage", "陷阱伤害"),
                                        ("enemyHealth", "Enemies’ health", "敌人生命"),
                                        ("enemyDamage", "Enemies’ damage", "敌人伤害")] {
            let title = language == .en ? english : chinese
            let id = domain + "." + key
            let row = assist.rows.first { $0.id == id }!
            func nativeField(_ node: NSView) -> NSTextField? {
                if let field = node as? NSTextField, field.accessibilityLabel() == title { return field }
                return node.subviews.lazy.compactMap(nativeField).first
            }
            func enter(_ text: String) {
                guard let field = nativeField(root), window.makeFirstResponder(field),
                      let editor = field.currentEditor() as? NSTextView else { preconditionFailure("missing Assist text editor") }
                editor.selectAll(nil)
                editor.insertText(text, replacementRange: editor.selectedRange())
                precondition(window.makeFirstResponder(nil), "native Assist field did not commit")
            }
            wait("AX exposes localized Assist name and percentage value: \(id)") {
                root.layoutSubtreeIfNeeded()
                return nativeField(root)?.accessibilityLabel() == title
                    && nativeField(root)?.accessibilityValue() as? String == initial
            }
            let before = assistWrites()
            enter("1.5×")
            let legacyError = localization.string("host.percent.legacyFactor", arguments: ["150"])
            wait("localized legacy-factor diagnostic exposed through AX") {
                assist.hasFailedDraft(row) && nativeField(root)?.accessibilityHelp() == legacyError
            }
            precondition(assistWrites() == before)
            enter("101%")
            let rangeError = localization.string("host.percent.range", arguments: ["20", "100"])
            wait("localized range diagnostic exposed through AX without staging") {
                assist.hasFailedDraft(row) && nativeField(root)?.accessibilityHelp() == rangeError
            }
            precondition(assistWrites() == before)
            enter("75%")
            wait("a valid Assist edit staged exactly once") {
                !assist.busy && !assist.queryLoading && assistWrites() == before + 1
                    && assist.review.count == 1 && assist.review.actions.first?.id == id && assist.review.actions.first?.after == "75%"
                    && nativeField(root)?.accessibilityValue() as? String == "75%"
            }
            assist.unstage(id, baseline: row.baselineGeneration)
            wait("undo restored original Assist value") {
                !assist.busy && !assist.queryLoading && assist.review.count == 0 && nativeField(root)?.accessibilityValue() as? String == initial
            }
        }
    }
    windows.closeAll()
    wait("closed native Assist workspace") { !session.currentStatus.busy && assist.workspaceID == nil }
    print("Loaded Assist UI: \(language.rawValue), six native fields, AX, validation, staging and undo")
}
precondition(assistWrites() == 12)
"""


def main():
    protocol = str(json.loads((ROOT / "Modules/deadcells/module.json").read_bytes())["protocolVersion"])
    with tempfile.TemporaryDirectory(prefix="mgt-deadcells-save-refresh-") as temporary:
        home = Path(temporary).resolve()
        worker = home / "worker.py"
        worker.write_text(WORKER.replace("__MODULE_PROTOCOL__", protocol))
        swift = home / "Probe.swift"
        swift.write_text("import AppKit\n" + main_actor_entrypoint(JOURNEY))
        probe = build_offline_fixture("deadcells_save_refresh_macos",
            games=("deadcells",),
            harness_sources=[
                ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
                ROOT / "tests/fixtures/swift/NativeAccessibility.swift",
                ROOT / "Modules/deadcells/tests/fixtures/LoadedWorkshopJourney.swift",
                swift,
            ],
            output=home / "probe",
            cwd=home,
        )
        launch_fixture(
            [probe, FixtureWorker(sys.executable), worker, home, protocol],
            journey="deadcells_save_refresh",
            provisional=True,
            cwd=home,
            check=True,
            env={**os.environ, "HOME": str(home), "CFFIXED_USER_HOME": str(home), "TMPDIR": str(home)},
        )


if __name__ == "__main__":
    main()
