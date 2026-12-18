"""Native AppKit Save Editor case for the Hades frontend suite (#751)."""

WORKER = r'''
import json, pathlib, sys, time

log_path = pathlib.Path(__file__).with_suffix(".commands.jsonl")
state = {
    "baseline": "gen-1",
    "query_count": 0,
    "apply_count": 0,
    "staged": [],
    "fail_query": False,
    "target": {"rootId": "main", "relativePath": "Profile1.sav"},
}

def make_rows(offset, parent_id=None, domain="resources"):
    baseline = state["baseline"]
    if parent_id == "row:container":
        return [{
            "baselineGeneration": baseline,
            "content": None,
            "id": "row:child",
            "name": "Child Count",
            "englishName": "Child Count",
            "group": "Nested",
            "groupId": "nested",
            "owner": "Profile",
            "ownerId": "profile",
            "valueType": "number",
            "displayValue": "3",
            "typedValue": {"luaType": "number", "value": 3},
            "editable": True,
            "operations": ["set"],
            "hasChildren": False,
            "warning": None,
            "choices": None,
        }]
    return [
        {
            "baselineGeneration": baseline,
            "content": None,
            "id": "row:bool",
            "name": "Boolean Switch",
            "englishName": "Boolean Switch",
            "group": "General",
            "groupId": "general",
            "owner": "Profile",
            "ownerId": "profile",
            "valueType": "boolean",
            "displayValue": "false",
            "typedValue": {"luaType": "boolean", "value": False},
            "editable": True,
            "operations": ["set", "unset"],
            "hasChildren": False,
            "warning": None,
            "choices": None,
        },
        {
            "baselineGeneration": baseline,
            "content": None,
            "id": "row:container",
            "name": "Container Row",
            "englishName": "Container Row",
            "group": "General",
            "groupId": "general",
            "owner": "Profile",
            "ownerId": "profile",
            "valueType": "table",
            "displayValue": "{ 1 entry }",
            "typedValue": {"luaType": "table", "arraySize": 0, "hashSize": 1, "entries": []},
            "editable": True,
            "operations": ["set", "append", "unset"],
            "hasChildren": True,
            "warning": "Table warning",
            "choices": None,
        },
    ]

def review_payload():
    actions = []
    for entry_id, op, val in state["staged"]:
        name = "Boolean Switch" if entry_id == "row:bool" else "Container Row"
        actions.append({
            "id": entry_id,
            "name": "Child Count" if entry_id == "row:child" else name,
            "before": "false" if entry_id == "row:bool" else "{}",
            "after": "true" if op == "set" and val == {"luaType": "boolean", "value": True} else "updated",
            "operation": op,
            "valueType": {"row:bool": "boolean", "row:child": "number"}.get(entry_id, "table"),
            "owner": "Fixture Owner",
            "group": "Fixture Group",
            "operations": ["set", "unset"] if entry_id == "row:bool" else ["set", "append", "unset"],
            "hasChildren": entry_id != "row:bool",
            "typedValue": val,
            "typedKey": None,
            "effects": [{"id": "fx:1", "name": "Linked Effect", "before": "0",
                         "after": "detail" * 30}] if entry_id == "row:bool" else [],
        })
    return {
        "baselineGeneration": state["baseline"],
        "actions": actions,
        "count": len(actions),
        "effectCount": sum(len(item["effects"]) for item in actions),
    }

for raw in sys.stdin:
    req = json.loads(raw)
    cmd = req["command"]
    params = req.get("params", {})
    with log_path.open("a", encoding="utf-8") as handle:
        handle.write(json.dumps(req, sort_keys=True) + "\n")
    ok = True
    result = {}
    failure = None
    if cmd == "catalog":
        result = {}
    elif cmd == "save_editor_inventory":
        file1 = {"rootId": "main", "relativePath": "Profile1.sav", "profile": "Profile 1", "variant": "main"}
        result = {
            "sources": [file1],
            "targets": [file1, dict(file1, relativePath="Profile2.sav", profile="Profile 2")],
            "defaultSource": {"rootId": "main", "relativePath": "Profile1.sav"},
        }
        if pathlib.Path(__file__).with_suffix(".checkpoint").exists():
            checkpoint = dict(file1, relativePath="Profile1_Temp.sav", variant="_Temp")
            result["sources"].append(checkpoint)
            result["targets"].append(checkpoint)
            result["defaultSource"] = {"rootId": "main", "relativePath": "Profile1_Temp.sav"}
        if pathlib.Path(__file__).with_suffix(".manual-sources").exists():
            result["sources"].append(dict(file1, relativePath="Profile2_Archive.sav", profile="Profile 2"))
            result["defaultSource"] = None
        if params.get("snapshotId") == "damaged-fixture":
            result["defaultSource"] = None
            result["sourceIssues"] = [{"rootId": "main", "relativePath": "Profile3.sav",
                                       "presentation": "hades.saveEditor.error.checksumMismatch"}]
            result["recoveryTargets"] = [dict(file1, relativePath="Profile3.sav", profile="Profile 3")]
    elif cmd == "save_editor_preview_recovery":
        source = dict(params["source"])
        source["kind"] = "managedBackup" if "snapshotId" in params else "currentFile"
        if "snapshotId" in params:
            source["snapshotId"] = params["snapshotId"]
        result = {"source": source, "target": params["target"], "sourceSHA256": "a" * 64,
                  "targetSHA256": "b" * 64, "confirmationId": req["id"]}
        state["repair"] = result
    elif cmd == "save_editor_confirm_recovery":
        plan = state.pop("repair")
        assert plan["confirmationId"] == params["confirmationId"]
        result = dict(plan, recovered=True, verified=True, installedSHA256="a" * 64, previousSnapshotId="pre-restore-1")
        if pathlib.Path(__file__).with_suffix(".recovery-malformed").exists():
            result["installedSHA256"] = "c" * 64
    elif cmd == "save_editor_open":
        source = params["source"]
        if source["relativePath"] == "Profile2_Archive.sav" and pathlib.Path(__file__).with_suffix(".reject-read").exists():
            ok = False
            failure = {"code": "source_missing", "presentation": "hades.saveEditor.error.operationFailed", "arguments": []}
        result = {
            "workspaceId": "ws-1",
            "baselineGeneration": state["baseline"],
            "source": {"kind": "currentFile", "snapshotId": None, **source},
            "sourceSHA256": "abc123",
            "target": params.get("target"),
            "domains": ["all", "resources", "progression", "equipment", "relationships", "narrative", "statistics", "history", "advanced"],
            "review": review_payload(),
        }
    elif cmd == "save_editor_target":
        hold = pathlib.Path(__file__).with_suffix(".hold-target")
        deadline = time.monotonic() + 10
        while hold.exists() and time.monotonic() < deadline:
            time.sleep(0.01)
        if pathlib.Path(__file__).with_suffix(".refuse-target").exists():
            ok = False
            failure = {"code": "not_found", "presentation": "hades.saveEditor.error.operationFailed", "arguments": []}
        else:
            state["target"] = params["target"]
            result = {
                "workspaceId": "ws-1",
                "baselineGeneration": state["baseline"],
                "source": {"kind": "currentFile", "snapshotId": None, "rootId": "main", "relativePath": "Profile1.sav"},
                "sourceSHA256": "abc123",
                "target": state["target"],
                "domains": ["all", "resources", "progression", "equipment", "relationships", "narrative", "statistics", "history", "advanced"],
                "review": review_payload(),
            }
    elif cmd == "save_editor_query":
        state["query_count"] += 1
        if params.get("query") == "fail-query":
            ok = False
            failure = {
                "code": "query_failed",
                "presentation": "hades.saveEditor.invalidResponse",
                "arguments": [],
                "recoveryPath": "/tmp/mgt-fixture-recovery",
            }
        else:
            offset = int(params.get("offset", 0))
            parent_id = params.get("parentId")
            rows = make_rows(offset, parent_id=parent_id, domain=params.get("domain", "resources"))
            if params.get("query") == "catalog-fixture":
                rows.append(dict(rows[0], id="row:second-owner", owner="Second owner", ownerId="second",
                                 name="Second Switch", englishName="Second Switch"))
            crumbs = [{"id": "row:container", "name": "Container Row"}] if parent_id == "row:container" else []
            result = {
                "baselineGeneration": state["baseline"],
                "rows": rows,
                "total": 85 if not parent_id else 1,
                "offset": offset,
                "limit": 40,
                "breadcrumbs": crumbs,
                "parentId": parent_id,
            }
    elif cmd == "save_editor_stage":
        hold = pathlib.Path(__file__).with_suffix(".hold-stage")
        deadline = time.monotonic() + 5
        while hold.exists():
            if time.monotonic() >= deadline:
                raise RuntimeError("native fixture did not release save_editor_stage")
            time.sleep(0.005)
        entry_id = params["entryId"]
        op = params["operation"]
        val = params.get("value")
        state["staged"] = [item for item in state["staged"] if item[0] != entry_id]
        state["staged"].append((entry_id, op, val))
        result = review_payload()
    elif cmd == "save_editor_unstage":
        entry_id = params["entryId"]
        state["staged"] = [item for item in state["staged"] if item[0] != entry_id]
        result = review_payload()
    elif cmd == "save_editor_cancel":
        state["staged"] = []
        result = review_payload()
    elif cmd == "save_editor_detail":
        rows = make_rows(0) + make_rows(0, parent_id="row:container")
        match = next((r for r in rows if r["id"] == params["entryId"]), rows[0])
        result = {"row": match}
    elif cmd == "save_editor_apply" and pathlib.Path(__file__).with_suffix(".running").exists() and not params.get("allowRunning", True):
        ok = False
        failure = {"code": "save_target_running", "presentation": "host.save.error.targetRunning", "arguments": []}
    elif cmd == "save_editor_apply":
        state["apply_count"] += 1
        state["baseline"] = f"gen-{state['apply_count'] + 1}"
        staged_count = len(state["staged"])
        state["staged"] = []
        draft_ids = params.get("draftEntryIds", [])
        result = {
            "baselineGeneration": state["baseline"],
            "applied": True,
            "verified": True,
            "installedSHA256": "def456",
            "source": {"kind": "currentFile", "snapshotId": None, "rootId": "main", "relativePath": "Profile1.sav"},
            "hot": pathlib.Path(__file__).with_suffix(".running").exists(),
            "runtimeReloaded": False,
            "previousSnapshotId": "snap-1",
            "target": state["target"],
            "maintenanceWarning": None,
            "namingWarning": None,
            "continuousDraftEntryIds": [item for item in draft_ids if item != "row:retired"],
            "changeCount": staged_count,
        }
    elif cmd == "save_editor_close":
        result = {"closed": True}
    reply = {
        "type": "result",
        "id": req["id"],
        "protocolVersion": 6,
        "moduleProtocolVersion": MODULE_VERSION,
        "gameID": "hades",
        "ok": ok,
    }
    if ok:
        reply["result"] = result
    else:
        assert failure is not None, "fixture failure must provide an error receipt"
        reply["error"] = failure
    print(json.dumps(reply), flush=True)
'''

HARNESS = r'''
import AppKit
import Foundation
import SwiftUI

private func fail(_ message: String) -> Never {
    fputs("FAIL: \(message)\n", stderr)
    exit(1)
}

private func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fail(message) }
}

private func pump(_ seconds: TimeInterval = 0.05) {
    RunLoop.current.run(until: Date().addingTimeInterval(seconds))
}

private func commands(at url: URL) -> [[String: Any]] {
    guard let raw = try? String(contentsOf: url, encoding: .utf8) else { return [] }
    return raw.split(separator: "\n").compactMap {
        try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
    }
}

enum HadesSaveEditorJourney: String {
    case editing = "native_save_editor"
    case inventory = "native_save_inventory"
}

@MainActor
func runHadesSaveEditorUI(_ journey: HadesSaveEditorJourney, folder: URL, python: URL) throws {
    func recordPhase(_ stage: String) {
        try? stage.write(to: folder.appendingPathComponent("native-phase.txt"), atomically: true, encoding: .utf8)
    }
    func wait(_ message: String, timeout: TimeInterval = 5, _ condition: () -> Bool) {
        recordPhase("wait: " + message)
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { pump(0.02) }
        check(condition(), message)
        recordPhase("passed: " + message)
    }

    recordPhase("start AppKit")
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    app.finishLaunching()
    enableNativeAccessibility()

    let defaults = InMemoryDefaults()
    defaults.set(TrainerPresentationLanguage.en.rawValue, forKey: TrainerLocalizationStore.userDefaultsKey)
    let localization = TrainerLocalizationStore(defaults: defaults)
    localization.registerModulePresentation(prefix: HadesGameModule.presentationKeyPrefix) {
        HadesGameModule.presentationText(key: $0, arguments: $1, language: $2)
    }
    func text(_ key: String) -> String { localization.string(key) }
    func press(_ title: String, in view: NSView) {
        wait("missing native button: " + title) {
            namedNativeControl(view, role: "AXButton", name: title)?.enabled == true
        }
        check(namedNativeControl(view, role: "AXButton", name: title)?.press() == true, "could not press " + title)
    }
    func click(_ point: NSPoint, in window: NSWindow) {
        let now = ProcessInfo.processInfo.systemUptime
        func event(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: now,
                               windowNumber: window.windowNumber, context: nil,
                               eventNumber: 2, clickCount: 1, pressure: 1)!
        }
        var downReachedMonitor = false
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            if event.window === window && event.timestamp == now { downReachedMonitor = true }
            return event
        }
        defer { if let monitor { NSEvent.removeMonitor(monitor) } }
        // Native button tracking may take the queued up event during sendEvent.
        app.postEvent(event(.leftMouseUp), atStart: true)
        app.sendEvent(event(.leftMouseDown))
        if let up = app.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true) {
            app.sendEvent(up)
        }
        check(downReachedMonitor, "native click bypassed the local mouse-down monitors")
        pump()
    }
    func clickButton(_ title: String, in window: NSWindow) {
        let root = window.contentView!
        root.layoutSubtreeIfNeeded()
        guard let button = namedNativeControl(root, role: "AXButton", name: title),
              button.enabled, !button.frame.isEmpty else {
            fail("no mouse target for " + title)
        }
        click(window.convertPoint(fromScreen: NSPoint(x: button.frame.midX, y: button.frame.midY)), in: window)
    }
    func decide(_ key: String, in window: NSWindow, model: HadesSaveEditorModel) {
        let title = text("host.saveEditor.discardPrompt." + key)
        func button(in view: NSView) -> NSButton? {
            if let button = view as? NSButton, button.title == title { return button }
            return view.subviews.lazy.compactMap { button(in: $0) }.first
        }
        func decision() -> NSButton? {
            var front = window
            while let next = front.attachedSheet { front = next }
            guard front !== window else { return nil }
            return front.contentView.flatMap { button(in: $0) }
        }
        wait("discard prompt missing " + key) { decision()?.isEnabled == true }
        decision()!.performClick(nil)
        wait("discard decision did not settle") { model.pendingExit == nil }
    }

    func findChildField(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable, field.accessibilityLabel() == "Child Count" {
            return field
        }
        return view.subviews.lazy.compactMap { findChildField(in: $0) }.first
    }

    let windows = TrainerToolWindowStore()
    let worker = folder.appendingPathComponent("worker.py")
    recordPhase("start fixture worker")
    let commandLog = worker.deletingPathExtension().appendingPathExtension("commands.jsonl")
    let process = BackendProcess(executableURL: python, argumentsPrefix: ["-u"], forceKillDelay: 0.1)
    let session = TrainerBackendSession(client: BackendClient(process: process))
    try session.start(
        descriptor: HadesGameModule.descriptor,
        backendScriptURL: worker,
        applyPayload: { _ in },
        resetGameState: {},
        log: { _ in }
    )

    switch journey {
    case .editing:
        let editor = HadesSaveEditorModel(session: session)
        let window = windows.open(id: "hades-save-ui-parity", title: "Hades Save UI Parity", localization: localization, theme: .standard) {
            HadesSaveEditorView.windowContent(editor)
        }
        window.setContentSize(NSSize(width: 980, height: 700))
        wait("initial save editor rows loaded (failures=\(editor.failures), ws=\(String(describing: editor.workspaceID)), rows=\(editor.rows.count))") {
            editor.workspaceID != nil && !editor.busy && !editor.queryLoading && !editor.rows.isEmpty
        }
        let root = window.contentView!
        root.layoutSubtreeIfNeeded(); pump()

        func identified(_ id: String) -> NativeAccessibilityControl? {
            nativeAccessibilityControls(root).first { $0.identifier == id }
        }
        func choose(_ id: String) {
            wait("native control unavailable: \(id)") { identified(id)?.enabled == true }
            check(identified(id)?.press() == true, "could not press " + id)
            pump()
        }
        func actionBounds() -> (apply: NSRect, target: NSRect) {
            root.layoutSubtreeIfNeeded()
            let bounds = window.convertToScreen(root.convert(root.bounds, to: nil))
            guard let apply = namedNativeControl(root, role: "AXButton", name: text("hades.saveEditor.apply")),
                  let target = identified("hades.saveEditor.target") else { fail("write controls missing") }
            check(bounds.contains(apply.frame) && bounds.contains(target.frame)
                  && target.frame.maxX <= apply.frame.minX && abs(target.frame.midY - apply.frame.midY) < 8,
                  "target and Apply must fit alongside one another at 980 × 700")
            // AX reports screen coordinates. AppKit can move the whole tool
            // window, especially while positioning attached sheets on the runner.
            // Measure the row's actual position inside the editor instead.
            return (apply.frame.offsetBy(dx: -bounds.minX, dy: -bounds.minY),
                    target.frame.offsetBy(dx: -bounds.minX, dy: -bounds.minY))
        }
        check(root.bounds.size == NSSize(width: 980, height: 700), "fixture is not at the minimum window size")
        let initialActionBounds = actionBounds()
        func assertActionBounds(_ phase: String) {
            let current = actionBounds()
            check(current == initialActionBounds,
                  "\(phase) moved the write controls within the editor: \(initialActionBounds) → \(current)")
        }
        let windowOrigin = window.frame.origin
        window.setFrameOrigin(NSPoint(x: windowOrigin.x + 20, y: windowOrigin.y - 10))
        check(window.frame.origin != windowOrigin, "fixture window did not relocate")
        assertActionBounds("Relocating the entire window")
        window.setFrameOrigin(windowOrigin)

        // 1. Header subtitle, section header, paging bar, workbench refresh, toggle, overflow menu.
        check(namedNativeControl(root, role: "AXStaticText", name: "Profile1.sav") != nil,
              "window header subtitle did not surface active source")
        for domain in HadesSaveEditorDomain.allCases {
            let button = identified("hades.saveEditor.scope." + domain.rawValue)
            check(button?.enabled == true && button?.label == text(domain.titleKey),
                  "native domain missing: " + domain.rawValue)
        }
        choose("hades.saveEditor.scope.equipment")
        wait("scope control did not reload the selected native domain") {
            editor.domain == .equipment && !editor.queryLoading
        }
        editor.search = "catalog-fixture"
        wait("search did not return its two owners") {
            !editor.queryLoading && editor.rows.contains { $0.ownerId == "second" }
        }
        choose("hades.saveEditor.owner.second")
        check(namedNativeControl(root, role: "AXCheckBox", name: "Second Switch") != nil
              && namedNativeControl(root, role: "AXCheckBox", name: "Boolean Switch") == nil,
              "the selected owner did not replace the inspector")
        localization.language = .zhCN
        wait("localized UI lost its selected owner") {
            !editor.queryLoading && identified("hades.saveEditor.scope.all")?.label == "全部内容"
                && namedNativeControl(root, role: "AXCheckBox", name: "Second Switch") != nil
        }
        _ = actionBounds()
        localization.language = .en
        wait("English scope labels did not return") {
            !editor.queryLoading && identified("hades.saveEditor.scope.all")?.label == "All Content"
        }
        choose("hades.saveEditor.owner.profile")
        check(namedNativeControl(root, role: "AXCheckBox", name: "Boolean Switch") != nil
              && namedNativeControl(root, role: "AXCheckBox", name: "Second Switch") == nil,
              "owner navigation lost the first inspector")
        editor.search = ""
        choose("hades.saveEditor.scope." + HadesSaveEditorDomain.resources.rawValue)
        wait("fixture resources were not restored") {
            !editor.queryLoading && editor.domain == .resources && editor.rows.count == 2
        }

        let prevTitle = text("hades.saveEditor.previous")
        let nextTitle = text("hades.saveEditor.next")
        let pageSummary = localization.string("hades.saveEditor.pageSummary", arguments: ["1", "40", "85"])
        check(namedNativeControl(root, role: "AXStaticText", name: pageSummary) != nil,
              "localized pagination summary missing: expected \(pageSummary)")
        check(namedNativeControl(root, role: "AXButton", name: text("hades.saveEditor.source.refreshFiles")) != nil,
              "Refresh Files button copy did not match Hades II parity")
        check(HadesPresentation.text("hades.saveEditor.domain.all", language: .zhCN) == "全部内容"
              && HadesPresentation.text("hades.saveEditor.domain.all", language: .en) == "All Content"
              && text("host.saveEditor.discardPrompt.title") == "Discard unsaved changes?",
              "All category or source-switch confirmation copy missing")
        guard let prevBtn = namedNativeControl(root, role: "AXButton", name: prevTitle),
              let nextBtn = namedNativeControl(root, role: "AXButton", name: nextTitle),
              !prevBtn.enabled, nextBtn.enabled, nextBtn.help == nextTitle, prevBtn.help == prevTitle,
              nextBtn.press() else {
            fail("unified TrainerSaveEditorPagingBar buttons missing or misconfigured")
        }
        wait("paging next moved to offset 40") { !editor.queryLoading && editor.offset == 40 }
        check(editor.canPreviousPage, "previous eligibility missing after next-page reply")
        let beforeBusyPage = commands(at: commandLog).filter { $0["command"] as? String == "save_editor_query" }.count
        editor.query(offset: editor.offset)
        check(editor.queryLoading && !editor.canNextPage && !editor.canPreviousPage,
              "pagination should be locked by active query")
        editor.nextPage()
        editor.previousPage()
        wait("explicit refresh query completed without queued page navigation") {
            !editor.queryLoading && commands(at: commandLog).filter {
                $0["command"] as? String == "save_editor_query"
            }.count == beforeBusyPage + 1
        }
        check(editor.offset == 40 && editor.canPreviousPage,
              "rejected navigation mutated the visible page or history")
        guard let prevAgain = namedNativeControl(root, role: "AXButton", name: prevTitle),
              prevAgain.enabled, prevAgain.press() else {
            fail("previous page button did not re-enable on offset 40")
        }
        wait("paging previous returned to offset 0") { !editor.queryLoading && editor.offset == 0 }

        // A new search must invalidate old page navigation before the debounce fires.
        // Navigating in that window must not cancel the search or carry its old offset.
        guard let nextForSearch = namedNativeControl(root, role: "AXButton", name: nextTitle),
              nextForSearch.enabled, nextForSearch.press() else {
            fail("could not enter second page before search debounce test")
        }
        wait("second page reopened") { !editor.queryLoading && editor.offset == 40 }
        let beforeSearchQueries = commands(at: commandLog).filter {
            $0["command"] as? String == "save_editor_query"
        }.count
        editor.search = "filtered"
        check(!editor.canPreviousPage && !editor.canNextPage,
              "new search allowed navigation with stale page context")
        editor.nextPage()
        editor.previousPage()
        wait("search debounce reset offset without an intervening page request") {
            let queries = commands(at: commandLog).filter { $0["command"] as? String == "save_editor_query" }
            guard queries.count == beforeSearchQueries + 1,
                  let params = queries.last?["params"] as? [String: Any] else { return false }
            return !editor.queryLoading && editor.offset == 0
                && params["query"] as? String == "filtered"
                && params["offset"] as? Int == 0
        }
        check(!editor.canPreviousPage && editor.canNextPage,
              "successful new search retained stale Back history")
        editor.search = ""
        wait("cleared search returned to first page") {
            let queries = commands(at: commandLog).filter { $0["command"] as? String == "save_editor_query" }
            guard queries.count == beforeSearchQueries + 2,
                  let params = queries.last?["params"] as? [String: Any] else { return false }
            return !editor.queryLoading && editor.offset == 0
                && params["query"] as? String == ""
                && params["offset"] as? Int == 0
        }

        let beforeRefresh = commands(at: commandLog).filter { $0["command"] as? String == "save_editor_query" }.count
        guard let refreshRowsBtn = namedNativeControl(root, role: "AXButton", name: text("hades.saveEditor.refreshRows")),
              refreshRowsBtn.enabled, refreshRowsBtn.press() else {
            fail("workbench refresh button missing or disabled")
        }
        wait("workbench refresh triggered save_editor_query") {
            commands(at: commandLog).filter { $0["command"] as? String == "save_editor_query" }.count == beforeRefresh + 1 && !editor.queryLoading
        }

        // Toggle via Core TrainerToggleControl switch (regular size, AXCheckBox).
        guard let switchCtrl = namedNativeControl(root, role: "AXCheckBox", name: "Boolean Switch"),
              switchCtrl.press() else {
            fail("TrainerToggleControl AXCheckBox missing in HadesSaveEditorField")
        }
        wait("boolean switch staged into review") { !editor.busy && !editor.queryLoading && editor.review.count == 1 }
        let beforeRead = commands(at: commandLog).count
        press(text("hades.saveEditor.read"), in: root)
        wait("staged edit did not request re-read approval") { editor.pendingExit == .read("main/Profile1.sav") }
        decide("keep", in: window, model: editor)
        check(editor.review.count == 1 && commands(at: commandLog).count == beforeRead,
              "declining a re-read discarded or submitted staged changes")

        // Overflow menu (TrainerOverflowMenu -> host.more) present on unsettable row.
        check(nativeAccessibilityControls(root).contains {
            ($0.help == localization.localized("host.more") || $0.label == localization.localized("host.more"))
                && ($0.role == "AXMenuButton" || $0.role == "AXPopUpButton")
        }, "TrainerOverflowMenu affordance missing on row with unset operation")

        // Browse child & return via borderless breadcrumb button.
        guard let browseBtn = namedNativeControl(root, role: "AXButton", name: text("hades.saveEditor.browse") + " Container Row"),
              browseBtn.enabled, browseBtn.press() else {
            fail("browse child button missing")
        }
        wait("entered Container Row child view") { !editor.queryLoading && editor.parentID == "row:container" }
        root.layoutSubtreeIfNeeded(); pump()
        guard let childField = findChildField(in: root),
              window.makeFirstResponder(childField), childField.currentEditor() != nil,
              window.makeFirstResponder(nil) else { fail("could not focus and leave the child scalar field") }
        check(editor.textDrafts["row:child"] == nil, "unchanged scalar field created a text draft")
        // Keep editing this numeric row while its older stage is awaiting a reply.
        // The acknowledged value belongs in Review, not over the new invalid input.
        guard let child = editor.rows.first(where: { $0.id == "row:child" }) else { fail("missing child") }
        let holdChildStage = worker.deletingPathExtension().appendingPathExtension("hold-stage")
        func enterChild(_ value: String) {
            guard let field = findChildField(in: root), window.makeFirstResponder(field),
                  let input = field.currentEditor() as? NSTextView else { fail("child editor unavailable") }
            input.insertText(value, replacementRange: NSRange(location: 0, length: (input.string as NSString).length))
            check(window.makeFirstResponder(nil), "could not complete child field edit")
        }
        try Data().write(to: holdChildStage)
        enterChild("42")
        wait("first numeric stage in flight") { editor.busy }
        enterChild("oops")
        check(editor.hasFailedDraft(child) && !editor.canApply, "invalid draft did not block Apply")
        try FileManager.default.removeItem(at: holdChildStage)
        wait("first numeric stage acknowledged") {
            !editor.busy && !editor.queryLoading
                && editor.review.actions.first(where: { $0.id == child.id })?.typedValue?.scalarText == "42"
        }
        let beforeBlockedApply = commands(at: commandLog).count
        editor.apply(baseline: child.baselineGeneration)
        check(editor.hasFailedDraft(child) && editor.textDrafts[child.id] == "oops" && !editor.canApply
              && commands(at: commandLog).count == beforeBlockedApply,
              "an older stage discarded the newer invalid draft or enabled Apply")
        enterChild("7")
        wait("corrected native child draft can be applied") {
            !editor.busy && !editor.queryLoading && editor.canApply && !editor.hasFailedDraft(child)
                && editor.textDrafts[child.id] == nil
                && editor.review.actions.first(where: { $0.id == child.id })?.typedValue?.scalarText == "7"
        }
        editor.unstage(child.id, baseline: child.baselineGeneration)
        wait("removed fixture numeric stage") { !editor.busy && !editor.queryLoading && editor.review.count == 1 }
        choose("hades.saveEditor.breadcrumb.root")
        wait("breadcrumb returned to root domain") { !editor.queryLoading && editor.parentID == nil }

        // 2. Opt-in Review: Revise -> native sheet + Cancel, and Edit Typed Value -> Esc dismissal edge cases.
        choose("hades.saveEditor.reviewToggle")
        guard let reviseBtn = namedNativeControl(root, role: "AXButton", name: text("hades.saveEditor.revise")),
              reviseBtn.enabled, reviseBtn.press() else {
            fail("Revise button missing in Changes drawer")
        }
        wait("Revise native sheet opened") { window.attachedSheet != nil }
        let reviseContent = window.attachedSheet!.contentView!
        reviseContent.layoutSubtreeIfNeeded(); pump()
        guard let reviseCancelBtn = namedNativeControl(reviseContent, role: "AXButton", name: text("host.cancel")),
              reviseCancelBtn.enabled, reviseCancelBtn.press() else {
            fail("Revise sheet Cancel button missing")
        }
        wait("Revise sheet dismissed") { window.attachedSheet == nil }

        // A real native mouse-down on Cancel must not stage the focused scalar
        // first. Preserve the previously acknowledged review entry.
        let scalarBaseline = editor.baselineGeneration!
        editor.stage("row:child", operation: "set", value: HadesSaveValue.number(5).object,
                     workspace: editor.workspaceID, baseline: scalarBaseline)
        wait("scalar draft acknowledged") {
            !editor.busy && editor.review.actions.contains { $0.id == "row:child" && $0.typedValue?.scalarText == "5" }
        }
        editor.detail("row:child", baseline: scalarBaseline)
        wait("native scalar Revise sheet opened") { window.attachedSheet != nil }
        let scalarSheet = window.attachedSheet!
        let scalarContent = scalarSheet.contentView!
        scalarContent.layoutSubtreeIfNeeded(); pump()
        guard let scalar = findChildField(in: scalarContent),
              scalarSheet.makeFirstResponder(scalar), let scalarEditor = scalar.currentEditor() as? NSTextView else {
            fail("could not focus native scalar in Revise")
        }
        let beforeScalarCancel = commands(at: commandLog).count
        scalarEditor.insertText("9", replacementRange: NSRange(location: 0, length: (scalarEditor.string as NSString).length))
        check(scalarEditor.string == "9", "native scalar did not retain changed draft")
        guard let nativeCancel = namedNativeControl(scalarContent, role: "AXButton", name: text("host.cancel")),
              nativeCancel.enabled, !nativeCancel.frame.isEmpty else {
            fail("native Cancel missing from scalar Revise")
        }
        let cancelPoint = scalarSheet.convertPoint(fromScreen: NSPoint(x: nativeCancel.frame.midX, y: nativeCancel.frame.midY))
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            app.sendEvent(NSEvent.mouseEvent(with: type, location: cancelPoint, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: scalarSheet.windowNumber,
                context: nil, eventNumber: 2, clickCount: 1, pressure: 1)!)
        }
        wait("physical scalar Cancel closed Revise without a stage") { window.attachedSheet == nil && !editor.busy }
        check(commands(at: commandLog).dropFirst(beforeScalarCancel).allSatisfy {
            !["save_editor_stage", "save_editor_apply"].contains($0["command"] as? String ?? "")
        }, "Cancel staged or applied the focused scalar")
        check(editor.review.actions.first { $0.id == "row:child" }?.typedValue?.scalarText == "5"
              && editor.textDrafts["row:child"] == nil, "Cancel changed the previously acknowledged scalar")
        editor.unstage("row:child", baseline: scalarBaseline)
        wait("scalar fixture removed") { !editor.busy && editor.review.count == 1 }

        // The same Done path handles Return and a click on the blocked sheet parent.
        guard let reviseReturn = namedNativeControl(root, role: "AXButton", name: text("hades.saveEditor.revise")),
              reviseReturn.enabled, reviseReturn.press() else { fail("Revise not available for Return path") }
        wait("Revise sheet reopened for Return") { window.attachedSheet != nil }
        let keySheetWindow = window.attachedSheet!
        let returnEvent = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: keySheetWindow.windowNumber,
            context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
            isARepeat: false, keyCode: 36
        )!
        app.sendEvent(returnEvent)
        wait("Return used Revise Done and closed the sheet") { window.attachedSheet == nil }

        guard let reviseOutside = namedNativeControl(root, role: "AXButton", name: text("hades.saveEditor.revise")),
              reviseOutside.enabled, reviseOutside.press() else { fail("Revise not available for outside-click path") }
        wait("Revise sheet reopened for outside click") { window.attachedSheet != nil }
        let outsideEvent = NSEvent.mouseEvent(
            with: .leftMouseDown, location: CGPoint(x: 12, y: 12), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1
        )!
        app.sendEvent(outsideEvent)
        wait("parent-window click used Revise Done and closed sheet") { window.attachedSheet == nil }

        choose("hades.saveEditor.reviewToggle")
        guard let editTypedBtn = namedNativeControl(root, role: "AXButton", name: "Edit Typed Value for Container Row"),
              editTypedBtn.enabled, editTypedBtn.press() else {
            fail("Edit Typed Value button missing on complex container row")
        }
        wait("HadesSaveTypedEditor sheet opened") { window.attachedSheet != nil }
        let sheetWindow = window.attachedSheet!
        let sheet = sheetWindow.contentView!
        sheet.layoutSubtreeIfNeeded(); pump()
        check(namedNativeControl(sheet, role: "AXCheckBox", name: text("hades.saveEditor.append")) != nil,
              "TrainerCheckboxControl append option missing in HadesSaveTypedEditor")
        func textViews(in view: NSView) -> [NSTextView] {
            (view as? NSTextView).map { [$0] } ?? view.subviews.flatMap(textViews)
        }
        func sendEsc(to targetWindow: NSWindow) {
            let esc = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: targetWindow.windowNumber,
                context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                isARepeat: false, keyCode: 53
            )!
            app.sendEvent(esc)
            pump()
        }
        guard let jsonEditor = textViews(in: sheet).first(where: { $0.isEditable && !$0.isFieldEditor }) else {
            fail("HadesSaveJSONEditor missing NSTextView")
        }
        check(sheetWindow.makeFirstResponder(jsonEditor), "failed to focus HadesSaveJSONEditor")
        jsonEditor.selectAll(nil)
        jsonEditor.insertText("invalid json draft", replacementRange: jsonEditor.selectedRange())
        let selection = NSRange(location: 3, length: 4)
        jsonEditor.setSelectedRange(selection)
        let beforeQuit = commands(at: commandLog).count
        var quitApproved: Bool?
        windows.approveApplicationClose(keeping: [:]) { quitApproved = $0 != nil }
        wait("typed draft did not request quit approval") { editor.pendingExit == .close }
        decide("keep", in: window, model: editor)
        wait("typed quit refusal did not restore focus and caret") {
            quitApproved == false && sheetWindow.firstResponder === jsonEditor && jsonEditor.selectedRange() == selection
        }
        check(jsonEditor.string == "invalid json draft" && commands(at: commandLog).count == beforeQuit,
              "cancelled quit rewrote or staged unfinished typed JSON")
        guard let doneBtn = namedNativeControl(sheet, role: "AXButton", name: text("host.done")),
              doneBtn.enabled, doneBtn.press() else {
            fail("HadesSaveTypedEditor Done button missing")
        }
        wait("invalid JSON stayed open with failed draft") { window.attachedSheet === sheetWindow && !editor.canApply }
        check(sheetWindow.makeFirstResponder(jsonEditor), "failed to refocus HadesSaveJSONEditor after error")
        sendEsc(to: sheetWindow)
        check(window.attachedSheet === sheetWindow && !editor.canApply,
              "Esc must use Done semantics: invalid JSON stays editable until corrected or explicitly cancelled")
        guard let invalidCancel = namedNativeControl(sheet, role: "AXButton", name: text("host.cancel")),
              invalidCancel.enabled, invalidCancel.press() else {
            fail("explicit Cancel missing after rejected Done")
        }
        wait("explicit Cancel discarded invalid draft and restored Apply") {
            window.attachedSheet == nil && editor.failures["row:container"] == nil && editor.canApply
        }

        // Reopen typed editor: Esc is Done and must commit valid edits without leaked activeEdits.
        guard let editTypedAgain = namedNativeControl(root, role: "AXButton", name: "Edit Typed Value for Container Row"),
              editTypedAgain.enabled, editTypedAgain.press() else {
            fail("Edit Typed Value button missing on reopen")
        }
        wait("HadesSaveTypedEditor reopened") { window.attachedSheet != nil }
        let reopenedSheetWindow = window.attachedSheet!
        let reopenedSheet = reopenedSheetWindow.contentView!
        reopenedSheet.layoutSubtreeIfNeeded(); pump()
        let reopenedJSON = textViews(in: reopenedSheet).first { $0.isEditable && !$0.isFieldEditor }!
        check(reopenedSheetWindow.makeFirstResponder(reopenedJSON), "failed to focus reopened HadesSaveJSONEditor")
        reopenedJSON.selectAll(nil)
        reopenedJSON.insertText("{\"luaType\":\"nil\"}", replacementRange: reopenedJSON.selectedRange())
        pump()
        check(!editor.canApply, "active edit did not guard Apply while typing")
        sendEsc(to: reopenedSheetWindow)
        wait("Esc Done committed valid typed edit without leaking activeEdits") {
            window.attachedSheet == nil && editor.canApply &&
                editor.review.actions.contains(where: { $0.id == "row:container" })
        }

        // Focused Hades I wiring check: a failure carrying a recovery path
        // keeps rows editable, locks Apply, and surfaces the Hades recovery banner.
        editor.search = "fail-query"
        editor.query()
        wait("recovery failure surfaced") { !editor.queryLoading && editor.recoveryPath != nil }
        root.layoutSubtreeIfNeeded(); pump()
        check(editor.recoveryUnresolved && editor.canEditRows && !editor.canApply,
              "Hades recovery state did not keep rows editable while locking Apply")
        check(namedNativeControl(root, role: "AXStaticText", name: text("hades.saveEditor.recovery")) != nil,
              "Hades recovery banner missing")
        editor.search = ""
        guard let recoveryTypedRow = editor.rows.first(where: { $0.id == "row:container" }) else {
            fail("Container Row missing during unresolved recovery")
        }
        var recoveryStagedAccepted: Bool?
        let recoveryCommitted = editor.commitJSON(
            recoveryTypedRow,
            text: "{\"luaType\":\"boolean\",\"value\":true}",
            workspace: editor.workspaceID
        ) { recoveryStagedAccepted = $0 }
        check(recoveryCommitted, "commitJSON refused valid typed draft during unresolved recovery")
        wait("typed draft staged in active recovery workspace") {
            !editor.busy && recoveryStagedAccepted == true &&
                editor.review.actions.contains(where: { $0.id == "row:container" })
        }
        check(editor.recoveryUnresolved && !editor.canApply,
              "staging typed draft cleared unresolved recovery Apply lock")
        var recoveryUnstagedAccepted: Bool?
        editor.unstage("row:container", baseline: recoveryTypedRow.baselineGeneration) {
            recoveryUnstagedAccepted = $0
        }
        wait("typed draft removed from Review during unresolved recovery") {
            !editor.busy && recoveryUnstagedAccepted == true &&
                !editor.review.actions.contains(where: { $0.id == "row:container" })
        }
        check(editor.recoveryUnresolved && !editor.canApply,
              "unstaging typed draft cleared unresolved recovery Apply lock")
        editor.requestReadCurrentSource()
        if editor.pendingExit != nil { editor.discardAndContinue() }
        wait("reopened clean save document after recovery check") { !editor.busy && !editor.queryLoading && editor.canEditRows }
        // Done is now an actual staged typed edit; restore the empty review state
        // before checking the independent basket-remove path below.
        editor.cancel(baseline: editor.baselineGeneration)
        wait("explicit discard cleared the previously accepted typed edit") {
            !editor.busy && editor.review.count == 0
        }
        let holdStage = worker.deletingPathExtension().appendingPathExtension("hold-stage")
        try Data().write(to: holdStage)
        guard let switchAgainForRemove = namedNativeControl(root, role: "AXCheckBox", name: "Boolean Switch"),
              switchAgainForRemove.press() else { fail("switch missing before trash remove") }
        wait("stage did not wait for its acknowledgment") { editor.busy }
        assertActionBounds("Pending stage")
        let displayed = editor.displayedDomain
        let nextScope: HadesSaveEditorDomain = displayed == .equipment ? .resources : .equipment
        choose("hades.saveEditor.scope." + nextScope.rawValue)
        check(editor.domain == nextScope && editor.displayedDomain == displayed,
              "a held stage disabled navigation or the requested scope remounted stale rows")
        try FileManager.default.removeItem(at: holdStage)
        wait("restaged switch and the requested scope settled") {
            !editor.busy && !editor.queryLoading && editor.review.count == 1 && editor.displayedDomain == nextScope
        }

        check(identified("hades.saveEditor.remove.row:bool") == nil
              && namedNativeControl(root, role: "AXCheckBox", name: "Boolean Switch") != nil,
              "staging replaced Browse with Review")
        choose("hades.saveEditor.reviewToggle")
        guard let removeBtn = nativeAccessibilityControls(root).first(where: {
            $0.identifier == "hades.saveEditor.remove.row:bool" && $0.label == "Remove change for Fixture Owner · Boolean Switch"
        }), removeBtn.enabled, removeBtn.press() else {
            fail("hades.saveEditor.remove.<id> trash button missing or unlabeled in Changes drawer")
        }
        wait("trash button unstaged row:bool") { !editor.busy && editor.review.count == 0 }

        // Re-stage & verify Changes header summary, write target path, inline switch in Changes,
        // retiredDrafts disclosure after Apply, and rich receipt without raw SHA-256.
        guard let switchAgain = namedNativeControl(root, role: "AXCheckBox", name: "Boolean Switch"),
              switchAgain.press() else { fail("switch missing before Apply") }
        wait("second stage ready") { !editor.busy && editor.canApply }
        root.layoutSubtreeIfNeeded(); pump()
        let basketSummary = localization.string("hades.saveEditor.basket.summary", arguments: ["1", "1"])
        check(identified("hades.saveEditor.reviewToggle")?.valueText == basketSummary,
              "Review button omitted the live requested/linked counts")
        assertActionBounds("Staging")
        choose("hades.saveEditor.reviewToggle")
        assertActionBounds("Opening Review")
        let booleanSwitches = nativeAccessibilityControls(root).filter { $0.role == "AXCheckBox" && $0.label == "Boolean Switch" }
        check(booleanSwitches.count == 1, "Review must keep one inline control without a hidden Browse duplicate")
        check(namedNativeControl(root, role: "AXStaticText", name: "Linked Effect") != nil,
              "physical linked effect unavailable in Review")
        let fullEffect = String(repeating: "detail", count: 30)
        func hasFullEffect() -> Bool {
            nativeAccessibilityControls(root).contains { $0.text == fullEffect }
        }
        check(!hasFullEffect(), "the long linked value was not summarized")
        choose("hades.saveEditor.deltaDisclosure.fx:1")
        wait("the expanded linked value was not exposed") { hasFullEffect() }
        choose("hades.saveEditor.deltaDisclosure.fx:1")
        wait("collapsing left the full linked value visible") { !hasFullEffect() }
        choose("hades.saveEditor.reviewToggle")
        check(editor.review.count == 1 && namedNativeControl(root, role: "AXCheckBox", name: "Boolean Switch") != nil,
              "returning to Browse lost the staged action or selected owner")

        editor.updateTextDraft("999", for: "row:retired")
        guard let applyBtn = namedNativeControl(root, role: "AXButton", name: text("hades.saveEditor.apply")),
              applyBtn.enabled, applyBtn.press() else { fail("Apply Changes button missing") }
        wait("Apply completed receipt") { !editor.busy && editor.receipt != nil }
        root.layoutSubtreeIfNeeded(); pump()
        check(editor.retiredDrafts.map(\.id) == ["row:retired"] && editor.textDrafts.isEmpty,
              "discontinued draft did not retire cleanly after Apply")
        check(namedNativeControl(root, role: "AXStaticText", name: text("hades.saveEditor.applied")) != nil,
              "verified receipt headline missing")
        let expectedSourceTarget = localization.string("hades.saveEditor.applyOutcome.sourceTarget", arguments: ["Profile1.sav", "Profile1.sav"])
        let expectedDisk = localization.string("hades.saveEditor.applyOutcome.disk", arguments: [
            text("hades.saveEditor.applyOutcome.mode.cold"),
            text("hades.saveEditor.applyOutcome.memory.notReloaded"),
        ])
        let expectedRecovery = localization.string("hades.saveEditor.applyOutcome.recovery", arguments: ["snap-1"])
        check(namedNativeControl(root, role: "AXStaticText", name: expectedSourceTarget) != nil
              && namedNativeControl(root, role: "AXStaticText", name: expectedDisk) != nil
              && namedNativeControl(root, role: "AXStaticText", name: expectedRecovery) != nil,
              "rich apply receipt lines missing")
        let receiptSHALines = nativeAccessibilityControls(root).filter {
            ($0.label ?? "").contains("def456") || ($0.text ?? "").contains("def456")
        }
        check(receiptSHALines.isEmpty,
              "receipt still rendered raw installed SHA-256 instead of rich summary: \(receiptSHALines.count)")

        wait("post-apply query settled") { !editor.busy && !editor.queryLoading }
        guard let switchForSecondApply = namedNativeControl(root, role: "AXCheckBox", name: "Boolean Switch"),
              switchForSecondApply.press() else { fail("switch missing before second Apply") }
        wait("repeated apply stage ready") { !editor.busy && editor.canApply }
        editor.updateTextDraft("888", for: "row:retired")
        let nextBaseline = editor.baselineGeneration
        editor.apply(baseline: nextBaseline)
        wait("second apply completed") { !editor.busy && !editor.queryLoading && editor.baselineGeneration != nextBaseline }
        check(editor.retiredDrafts.map(\.id) == ["row:retired"] && editor.retiredDrafts.first?.text == "888",
              "repeated Apply created duplicate retiredDrafts IDs or lost latest draft: \(editor.retiredDrafts)")

        let runningFlag = worker.deletingPathExtension().appendingPathExtension("running")
        FileManager.default.createFile(atPath: runningFlag.path, contents: Data())
        editor.stage("row:bool", operation: "set", value: ["luaType": "boolean", "value": false],
                     workspace: editor.workspaceID, baseline: editor.baselineGeneration!)
        wait("running draft staged") { !editor.busy && editor.canApply }
        let beforeHot = commands(at: commandLog).filter { $0["command"] as? String == "save_editor_apply" }.count
        editor.apply(baseline: editor.baselineGeneration)
        wait("one Apply wrote the running target") { !editor.busy && editor.receipt?.hot == true }
        check(commands(at: commandLog).filter { $0["command"] as? String == "save_editor_apply" }.count == beforeHot + 1,
              "hot Apply sent more than one request")
        try? FileManager.default.removeItem(at: runningFlag)

        // A target change owns the document controls until it settles. If a
        // second Stage sneaks behind it, its discarded acknowledgement must
        // not let Apply commit fields absent from the visible review.
        wait("target fixture initial query settled") { !editor.busy && !editor.queryLoading }
        editor.stage("row:container", operation: "set",
                     value: ["luaType": "table", "arraySize": 0, "hashSize": 0, "entries": []],
                     workspace: editor.workspaceID, baseline: editor.baselineGeneration!)
        wait("first change ready for review") {
            !editor.busy && !editor.queryLoading && editor.review.actions.map(\.id) == ["row:container"]
        }
        let previousTarget = editor.selectedTargetID
        guard let previousReceipt = editor.receipt, previousReceipt.target.id == previousTarget else {
            fail("verified receipt missing before target switch")
        }
        let previousReview = editor.review
        let receiptLabel = text("hades.saveEditor.applied")
        let attemptedTarget = "main/Profile2.sav"
        let beforeSameTarget = commands(at: commandLog).count
        editor.selectTarget(previousTarget, baseline: editor.baselineGeneration)
        wait("same target acknowledgment settled") {
            !editor.busy && commands(at: commandLog).count == beforeSameTarget + 1
        }
        check(editor.selectedTargetID == previousTarget && editor.review == previousReview
              && editor.receipt?.installedSHA256 == previousReceipt.installedSHA256
              && editor.receipt?.previousSnapshotId == previousReceipt.previousSnapshotId
              && commands(at: commandLog).last?["command"] as? String == "save_editor_target",
              "accepting the same physical target cleared its valid receipt or issued a write")

        let refuseTarget = worker.deletingPathExtension().appendingPathExtension("refuse-target")
        try Data().write(to: refuseTarget)
        let beforeRefusal = commands(at: commandLog).count
        editor.selectTarget(attemptedTarget, baseline: editor.baselineGeneration)
        wait("target refusal settled") { !editor.busy && editor.failures["target"] != nil }
        try FileManager.default.removeItem(at: refuseTarget)
        pump()
        check(editor.selectedTargetID == previousTarget && editor.review == previousReview
              && editor.receipt?.target.id == previousReceipt.target.id
              && editor.receipt?.installedSHA256 == previousReceipt.installedSHA256
              && editor.receipt?.previousSnapshotId == previousReceipt.previousSnapshotId
              && namedNativeControl(root, role: "AXStaticText", name: receiptLabel) != nil,
              "refused target switch changed the selection/draft or hid the prior verified Apply")
        check(commands(at: commandLog).dropFirst(beforeRefusal).map { $0["command"] as? String } == ["save_editor_target"],
              "refused target switch sent a command other than the target request")

        let holdTarget = worker.deletingPathExtension().appendingPathExtension("hold-target")
        FileManager.default.createFile(atPath: holdTarget.path, contents: Data())
        let beforeTarget = commands(at: commandLog).count
        editor.selectTarget(attemptedTarget, baseline: editor.baselineGeneration)
        wait("held target reaches worker") {
            editor.busy && commands(at: commandLog).dropFirst(beforeTarget).contains {
                $0["command"] as? String == "save_editor_target"
            }
        }
        root.layoutSubtreeIfNeeded(); pump()
        check(editor.selectedTargetID == previousTarget
              && editor.receipt?.installedSHA256 == previousReceipt.installedSHA256
              && editor.receipt?.previousSnapshotId == previousReceipt.previousSnapshotId
              && namedNativeControl(root, role: "AXStaticText", name: receiptLabel) != nil,
              "in-flight target request hid the prior receipt before acknowledgment")
        guard let toggleDuringTarget = namedNativeControl(root, role: "AXCheckBox", name: "Boolean Switch") else {
            fail("inline toggle missing while target change is held")
        }
        let toggleWasEnabled = toggleDuringTarget.enabled
        if toggleWasEnabled { _ = toggleDuringTarget.press(); pump() }
        try FileManager.default.removeItem(at: holdTarget)
        wait("target change and queued work settled") {
            !editor.busy && editor.selectedTargetID == attemptedTarget
        }
        pump()
        check(editor.receipt == nil && namedNativeControl(root, role: "AXStaticText", name: receiptLabel) == nil,
              "accepted retarget left the old Apply receipt visible beside the new target")
        check(editor.review == previousReview
              && commands(at: commandLog).dropFirst(beforeTarget).map { $0["command"] as? String } == ["save_editor_target"],
              "accepted retarget altered the review or issued an implicit write")
        let reviewedChanges = editor.review.count
        let hiddenStage = commands(at: commandLog).dropFirst(beforeTarget).contains {
            $0["command"] as? String == "save_editor_stage"
        }
        let beforeRetargetedApply = editor.baselineGeneration
        editor.apply(baseline: beforeRetargetedApply)
        wait("retargeted Apply settled") { !editor.busy && editor.baselineGeneration != beforeRetargetedApply }
        check(editor.receipt?.target.id == "main/Profile2.sav" && reviewedChanges == 1
              && editor.receipt?.changeCount == 1 && !hiddenStage && !toggleWasEnabled,
              "target change: enabled toggle=\(toggleWasEnabled), queued Stage=\(hiddenStage), reviewed=\(reviewedChanges), applied=\(String(describing: editor.receipt?.changeCount))")

        wait("post-Apply page settled") { !editor.busy && !editor.queryLoading && editor.canEditRows }
        // A read submitted while Retarget is in flight belongs to the old
        // reply epoch. Keep the latest browse intent when that epoch retires.
        let displayedBeforeRetarget = editor.displayedDomain
        let domainAfterRetarget: HadesSaveEditorDomain = displayedBeforeRetarget == .equipment ? .resources : .equipment
        let readRaceStart = commands(at: commandLog).count
        try Data().write(to: holdTarget)
        editor.selectTarget(previousTarget, baseline: editor.baselineGeneration)
        wait("second target request reached the held worker") {
            editor.busy && commands(at: commandLog).count == readRaceStart + 1
        }
        editor.selectDomain(domainAfterRetarget)
        check(editor.queryLoading && editor.displayedDomain == displayedBeforeRetarget,
              "pending read changed the displayed domain before a reply")
        try FileManager.default.removeItem(at: holdTarget)
        wait("retargeted browse settled") {
            !editor.busy && !editor.queryLoading && editor.selectedTargetID == previousTarget
        }
        check(editor.displayedDomain == domainAfterRetarget,
              "retarget discarded the pending domain read")
        let retargetReads = commands(at: commandLog).dropFirst(readRaceStart)
        check(retargetReads.map { $0["command"] as? String } ==
              ["save_editor_target", "save_editor_query", "save_editor_query"] &&
              retargetReads.dropFirst().allSatisfy {
                  ($0["params"] as? [String: Any])?["domain"] as? String == domainAfterRetarget.rawValue
              }, "retarget did not replace only the retired read")

        editor.search = "fail-query"
        editor.query()
        wait("query failure surfaced") { !editor.queryLoading && !editor.failures.isEmpty }
        check(!editor.canNextPage && !editor.canPreviousPage,
              "failed search must not enable stale paging")
        let beforeRejectedPaging = commands(at: commandLog).filter {
            $0["command"] as? String == "save_editor_query"
        }.count
        editor.nextPage()
        editor.previousPage()
        check(commands(at: commandLog).filter {
            $0["command"] as? String == "save_editor_query"
        }.count == beforeRejectedPaging, "failed search allowed a stale page request")

        window.performClose(nil); pump()
        if editor.pendingExit == .close { decide("discard", in: window, model: editor) }
        wait("first editor did not close") { !window.isVisible && editor.workspaceID == nil }

    case .inventory:
        // Follow the inventory on initial open, not the first file. A later
        // inventory change cannot silently switch a loaded document or target.
        let checkpoint = worker.deletingPathExtension().appendingPathExtension("checkpoint")
        FileManager.default.createFile(atPath: checkpoint.path, contents: Data())
        let resumed = HadesSaveEditorModel(session: session)
        resumed.open(language: localization.language)
        wait("checkpoint opened") { resumed.workspaceID != nil && !resumed.busy && !resumed.queryLoading }
        check(resumed.source?.relativePath == "Profile1_Temp.sav" && resumed.selectedTargetID == "main/Profile1_Temp.sav",
              "the active checkpoint was not opened as both source and destination")
        resumed.selectTarget("main/Profile2.sav", baseline: resumed.baselineGeneration)
        wait("explicit target selected") { !resumed.busy && resumed.selectedTargetID == "main/Profile2.sav" }
        try FileManager.default.removeItem(at: checkpoint)
        resumed.refreshInventory()
        wait("main is now the default") { !resumed.busy && resumed.sources.count == 1 }
        check(resumed.source?.relativePath == "Profile1_Temp.sav" && resumed.selectedTargetID == "main/Profile2.sav",
              "refresh changed the loaded checkpoint or the explicit write target")
        // Retargeting must not revive a page the user already superseded with
        // a debounced search, or submit that search ahead of its own timer.
        let debounceTargetHold = worker.deletingPathExtension().appendingPathExtension("hold-target")
        let beforeDebouncedRetarget = commands(at: commandLog).count
        try Data().write(to: debounceTargetHold)
        resumed.selectTarget("main/Profile1.sav", baseline: resumed.baselineGeneration)
        wait("target awaiting acknowledgement") {
            resumed.busy && commands(at: commandLog).count == beforeDebouncedRetarget + 1
        }
        resumed.query()
        let debounceStart = DispatchTime.now().uptimeNanoseconds
        resumed.search = "filtered"
        resumed.searchChanged()
        try FileManager.default.removeItem(at: debounceTargetHold)
        wait("scheduled source search settled after retarget") {
            !resumed.busy && !resumed.queryLoading && resumed.selectedTargetID == "main/Profile1.sav"
                && commands(at: commandLog).count == beforeDebouncedRetarget + 3
        }
        let debounceRequests = commands(at: commandLog).dropFirst(beforeDebouncedRetarget)
        let terms = debounceRequests.dropFirst().compactMap {
            ($0["params"] as? [String: Any])?["query"] as? String
        }
        check(debounceRequests.compactMap { $0["command"] as? String } ==
              ["save_editor_target", "save_editor_query", "save_editor_query"]
              && terms == ["", "filtered"]
              && DispatchTime.now().uptimeNanoseconds - debounceStart >= 200_000_000
              && resumed.source?.relativePath == "Profile1_Temp.sav",
              "retarget replayed a superseded page, skipped debounce, or changed the loaded source")
        resumed.close(); pump()

        // Populated inventory is not a trustworthy default. Preserve the
        // loaded source on refusal so reselecting the failed slot retries it.
        let manualSources = worker.deletingPathExtension().appendingPathExtension("manual-sources")
        FileManager.default.createFile(atPath: manualSources.path, contents: Data())
        let beforeManual = commands(at: commandLog).count
        let manualEditor = HadesSaveEditorModel(session: session)
        let manualWindow = windows.open(id: "manual-hades-save", title: "Manual Save", localization: localization, theme: .standard) {
            HadesSaveEditorView.windowContent(manualEditor)
        }
        wait("two selectable sources loaded") { !manualEditor.busy && manualEditor.sources.count == 2 }
        pump()
        check(manualEditor.workspaceID == nil && manualEditor.selectedSourceID.isEmpty,
              "inventory without an active default opened a source")
        check(commands(at: commandLog).dropFirst(beforeManual).compactMap { $0["command"] as? String }
              == ["save_editor_inventory"], "no-default inventory sent an unexpected source read")
        manualEditor.requestSourceChange("main/Profile1.sav")
        wait("selected source A opened") { !manualEditor.busy && manualEditor.source?.relativePath == "Profile1.sav" }
        let refusal = worker.deletingPathExtension().appendingPathExtension("reject-read")
        FileManager.default.createFile(atPath: refusal.path, contents: Data())
        manualEditor.updateTextDraft("unfinished before refused read", for: "row:child")
        manualEditor.requestSourceChange("main/Profile2_Archive.sav")
        wait("source B read requires approval") { manualEditor.pendingExit == .read("main/Profile2_Archive.sav") }
        decide("discard", in: manualWindow, model: manualEditor)
        wait("source B refusal settled") { !manualEditor.busy && manualEditor.failures["open"] != nil }
        check(manualEditor.selectedSourceID == "main/Profile1.sav" && manualEditor.source?.relativePath == "Profile1.sav"
              && manualEditor.textDrafts["row:child"] == "unfinished before refused read",
              "failed read lost the loaded source or its draft")
        try FileManager.default.removeItem(at: refusal)
        manualEditor.requestSourceChange("main/Profile2_Archive.sav")
        wait("retry still requires approval") { manualEditor.pendingExit == .read("main/Profile2_Archive.sav") }
        decide("discard", in: manualWindow, model: manualEditor)
        wait("source B retry opened") { !manualEditor.busy && manualEditor.source?.relativePath == "Profile2_Archive.sav" }
        check(commands(at: commandLog).dropFirst(beforeManual).filter { $0["command"] as? String == "save_editor_open" }.count == 3,
              "source reads were lost or duplicated")

        wait("manual editor is ready") { manualEditor.canEditRows && !manualEditor.busy && !manualEditor.queryLoading }
        check(!manualEditor.hasUnsavedWork, "successful re-read carried the old draft to a new source")
        manualEditor.detail("row:container", typed: true)
        wait("typed editor did not open") { manualWindow.attachedSheet != nil && !manualEditor.busy }
        let appendWindow = manualWindow.attachedSheet!
        let appendView = appendWindow.contentView!
        appendView.layoutSubtreeIfNeeded(); pump()
        let beforeAppend = commands(at: commandLog).count
        guard let appendToggle = namedNativeControl(appendView, role: "AXCheckBox", name: text("hades.saveEditor.append")),
              appendToggle.press() else { fail("cannot choose an unfinished table append") }
        wait("append with unsubmitted key/value was not counted") {
            manualEditor.hasUnsavedWork && manualEditor.review.count == 0
        }
        var appendQuitApproved: Bool?
        windows.approveApplicationClose(keeping: [:]) { appendQuitApproved = $0 != nil }
        wait("unsubmitted append did not request quit approval") { manualEditor.pendingExit == .close }
        decide("keep", in: manualWindow, model: manualEditor)
        check(appendQuitApproved == false && manualEditor.hasUnsavedWork, "Keep Editing discarded the append")
        press(text("host.cancel"), in: appendView)
        wait("explicit sheet Cancel left a hidden typed draft") {
            manualWindow.attachedSheet == nil && !manualEditor.hasUnsavedWork
        }
        pump()
        check(!manualEditor.hasUnsavedWork && commands(at: commandLog).count == beforeAppend,
              "late native editor binding resurrected a discarded append")
        manualEditor.browse("row:container", baseline: manualEditor.baselineGeneration)
        wait("manual editor showed the editable child row") { !manualEditor.queryLoading && manualEditor.rows.first?.id == "row:child" }
        let manualRoot = manualWindow.contentView!
        manualRoot.layoutSubtreeIfNeeded(); pump()
        let start = commands(at: commandLog).count
        guard let field = findChildField(in: manualRoot), manualWindow.makeFirstResponder(field),
              let fieldEditor = field.currentEditor() as? NSTextView else { fail("could not focus unstaged scalar") }
        fieldEditor.selectAll(nil)
        fieldEditor.insertText("99", replacementRange: fieldEditor.selectedRange())
        let scalarSelection = NSRange(location: 1, length: 1)
        fieldEditor.setSelectedRange(scalarSelection)
        check(manualEditor.review.count == 0 && manualEditor.textDrafts["row:child"] == "99",
              "fixture did not make a purely unstaged scalar draft")
        clickButton(text("host.done"), in: manualWindow)
        wait("clicking Done did not guard uncommitted text") { manualEditor.pendingExit == .close }
        decide("keep", in: manualWindow, model: manualEditor)
        wait("Done refusal lost original scalar selection") { field.currentEditor()?.selectedRange == scalarSelection }
        guard let red = manualWindow.standardWindowButton(.closeButton) else { fail("native close button missing") }
        click(red.convert(NSPoint(x: red.bounds.midX, y: red.bounds.midY), to: nil), in: manualWindow)
        wait("clicking native close did not guard uncommitted text") { manualEditor.pendingExit == .close }
        decide("keep", in: manualWindow, model: manualEditor)
        clickButton(text("hades.saveEditor.read"), in: manualWindow)
        wait("clicking re-read did not guard uncommitted text") {
            manualEditor.pendingExit == .read("main/Profile2_Archive.sav")
        }
        decide("keep", in: manualWindow, model: manualEditor)
        let target = manualEditor.selectedTargetID
        manualEditor.requestSourceChange("main/Profile1.sav")
        wait("source change did not guard uncommitted text") { manualEditor.pendingExit == .read("main/Profile1.sav") }
        decide("keep", in: manualWindow, model: manualEditor)
        check(manualEditor.selectedSourceID == "main/Profile2_Archive.sav"
              && manualEditor.selectedTargetID == target && manualEditor.textDrafts["row:child"] == "99"
              && manualEditor.review.count == 0 && commands(at: commandLog).count == start,
              "Keep Editing changed the source, target, draft, or command log")

        // Reuse a native close prompt as the first application vote. A later
        // veto must leave both documents open and must not write anything.
        let veto = HadesSaveEditorModel(session: session)
        let vetoWindow = windows.open(id: "z-veto", title: "Veto", localization: localization, theme: .standard) {
            HadesSaveEditorView.windowContent(veto)
        }
        wait("second editor inventory did not arrive") { !veto.busy && !veto.sources.isEmpty }
        veto.requestSourceChange("main/Profile1.sav")
        wait("second editor could not open") { veto.canEditRows && !veto.busy && !veto.queryLoading }
        veto.updateTextDraft("unfinished", for: "row:child")
        manualWindow.performClose(nil)
        wait("close did not start before app quit") { manualEditor.pendingExit == .close }
        var unanimous: Bool?
        windows.approveApplicationClose(keeping: [:]) { unanimous = $0 != nil }
        decide("discard", in: manualWindow, model: manualEditor)
        decide("keep", in: vetoWindow, model: veto)
        check(unanimous == false && manualWindow.isVisible && vetoWindow.isVisible
              && manualEditor.textDrafts["row:child"] == "99" && veto.textDrafts["row:child"] == "unfinished",
              "a veto discarded a draft or closed an approved window")
        let beforeDiscard = commands(at: commandLog).count
        manualWindow.performClose(nil)
        wait("close did not re-ask after cancelled quit") { manualEditor.pendingExit == .close }
        decide("discard", in: manualWindow, model: manualEditor)
        wait("confirmed discard did not close native window") { !manualWindow.isVisible && manualEditor.workspaceID == nil }
        vetoWindow.performClose(nil)
        decide("discard", in: vetoWindow, model: veto)
        check(!commands(at: commandLog).dropFirst(beforeDiscard).contains {
            ["save_editor_stage", "save_editor_apply"].contains($0["command"] as? String ?? "")
        }, "document discard sent an edit or disk write")
        do {
            let shared = TrainerSaveRecoveryState()
            func openRecovery(_ id: String) -> (HadesSaveEditorModel, NSWindow) {
                let model = HadesSaveEditorModel(session: session, snapshotID: "damaged-fixture", repairState: shared)
                let window = windows.open(id: id, title: "Recovery", localization: localization, theme: .standard) {
                    TrainerToolWindowContent(canClose: { !model.busy }, onClose: model.close) {
                        HadesSaveEditorView(model: model)
                    }
                }
                wait("classified inventory loaded") { !model.busy && model.repairTargets.count == 1 }
                guard let root = window.contentView else { fail("missing recovery editor") }
                root.layoutSubtreeIfNeeded(); pump()
                check(namedNativeControl(root, role: "AXStaticText", name: text("hades.saveEditor.error.checksumMismatch")) != nil,
                      "damage classification was not visible")
                return (model, window)
            }
            func press(_ title: String, in root: NSView) {
                root.layoutSubtreeIfNeeded(); pump()
                guard let button = namedNativeControl(root, role: "AXButton", name: text(title)),
                      button.enabled, button.press() else { fail("missing recovery action \(title)") }
            }
            func sheet(_ window: NSWindow) -> NSView {
                wait("recovery sheet visible") { window.attachedSheet?.contentView != nil }
                return window.attachedSheet!.contentView!
            }
            func prepare(_ model: HadesSaveEditorModel, in sheet: NSView) {
                check(model.recovery.sourceID.isEmpty && model.recovery.targetID.isEmpty && !model.canPreviewRepair,
                      "recovery opened with implicitly selected or writable files")
                model.selectRepairSource("main/Profile1.sav")
                check(!model.canPreviewRepair, "one selection was enough to preview")
                model.selectRepairTarget("main/Profile3.sav")
                press("hades.saveEditor.recovery.preview", in: sheet)
                wait("recovery preview loaded") { !model.busy && model.repairPlan != nil }
            }
            let (model, recoveryWindow) = openRecovery("hades-slot-recovery")
            check(model.workspaceID == nil, "damaged inventory unexpectedly opened a workspace")
            press("hades.saveEditor.recovery.title", in: recoveryWindow.contentView!)
            let surface = sheet(recoveryWindow)
            prepare(model, in: surface)
            check(model.repairPlan?.sourceSHA256 == String(repeating: "a", count: 64), "source digest not pinned")
            press("hades.saveEditor.recovery.confirm", in: surface)
            wait("recovery receipt visible") { !model.busy && model.recovery.receipt != nil }
            surface.layoutSubtreeIfNeeded(); pump()
            check(model.recovery.receipt?.previousSnapshotID == "pre-restore-1"
                  && namedNativeControl(surface, role: "AXStaticText", name: text("hades.saveEditor.recovery.wholeSetRestore")) != nil,
                  "recovery omitted the whole-set backup scope")
            press("host.done", in: surface)
            wait("receipt sheet dismissed") { recoveryWindow.attachedSheet == nil && !model.busy }

            let malformed = worker.deletingPathExtension().appendingPathExtension("recovery-malformed")
            FileManager.default.createFile(atPath: malformed.path, contents: Data())
            press("hades.saveEditor.recovery.title", in: recoveryWindow.contentView!)
            let next = sheet(recoveryWindow)
            prepare(model, in: next)
            press("hades.saveEditor.recovery.confirm", in: next)
            wait("unverified receipt surface") { !model.busy && model.repairUnconfirmed }
            let confirmCount = commands(at: commandLog).filter { $0["command"] as? String == "save_editor_confirm_recovery" }.count
            model.confirmRepair()
            check(model.recovery.receipt == nil && !model.canPreviewRepair, "unverified result allowed recovery")
            press("host.cancel", in: next)
            wait("unknown sheet dismissed") { recoveryWindow.attachedSheet == nil }
            recoveryWindow.performClose(nil); pump()
            let (reopened, reopenedWindow) = openRecovery("hades-slot-recovery-reopened")
            check(reopened.repairUnconfirmed && !reopened.canPreviewRepair, "closing cleared unknown recovery")
            press("hades.saveEditor.recovery.title", in: reopenedWindow.contentView!)
            press("hades.saveEditor.recovery.acknowledgeReview", in: sheet(reopenedWindow))
            wait("explicit review acknowledged") { !reopened.busy && !reopened.repairUnconfirmed }
            check(!reopened.canPreviewRepair && reopened.recovery.sourceID.isEmpty && reopened.recovery.targetID.isEmpty,
                  "acknowledgment reused old recovery selections")
            check(commands(at: commandLog).filter { $0["command"] as? String == "save_editor_confirm_recovery" }.count == confirmCount,
                  "unknown recovery was retried")
            press("host.cancel", in: sheet(reopenedWindow))
            wait("recovery dismissed") { reopenedWindow.attachedSheet == nil }
            reopenedWindow.performClose(nil); pump()
        }
    }

    recordPhase("stop fixture worker")
    session.stop(); pump()
    print("hades_\(journey.rawValue)_ok")
}
'''
