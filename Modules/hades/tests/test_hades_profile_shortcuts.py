"""Verify D4 in Hades I: Profiles save and restore shortcuts while older profiles keep bindings unchanged."""

MGT_PLATFORM = "macos"

import json
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "tests"))
from swift_test_compiler import compile_swift_test

if sys.platform != "darwin":
    raise SystemExit("macOS-only Hades I Profile shortcut parity test")

ROOT = Path(__file__).resolve().parents[3]
SWIFTC = shutil.which("swiftc")
PYTHON = shutil.which("python3")
if not SWIFTC or not PYTHON:
    raise SystemExit("swiftc/python3 required")

WORKER = r'''
import json, pathlib, sys
log_path = pathlib.Path(__file__).with_suffix(".commands.jsonl")
state_path = pathlib.Path(__file__).with_suffix(".state.json")

for raw in sys.stdin:
    req = json.loads(raw)
    cmd = req["command"]
    params = req.get("params", {})
    with log_path.open("a", encoding="utf-8") as handle:
        handle.write(json.dumps(req, sort_keys=True) + "\n")
    state = json.loads(state_path.read_text(encoding="utf-8"))
    if cmd == "save_profile":
        state.setdefault("profiles", {})[params["name"]] = {
            "shortcuts": params.get("shortcuts"),
        }
        state_path.write_text(json.dumps(state), encoding="utf-8")
        result = {
            "profiles": [{"id": name.encode("utf-8").hex(), "name": name, "updatedAt": "2026-11-23T00:00:00+00:00"} for name in sorted(state["profiles"])],
        }
    elif cmd == "load_profile":
        entry = state.get("profiles", {}).get(params["name"], {})
        result = dict(state["baseState"])
        result["profiles"] = [{"id": name.encode("utf-8").hex(), "name": name, "updatedAt": "2026-11-23T00:00:00+00:00"} for name in sorted(state.get("profiles", {}))]
        if "shortcuts" in entry and entry["shortcuts"] is not None:
            result["shortcuts"] = entry["shortcuts"]
    else:
        result = {} if cmd == "catalog" else dict(state["baseState"])
    print(json.dumps({
        "type": "result",
        "id": req["id"],
        "protocolVersion": 6,
        "moduleProtocolVersion": MODULE_VERSION,
        "gameID": "hades",
        "ok": True,
        "result": result,
    }), flush=True)
'''

HARNESS = r'''
import Foundation

func fail(_ message: String) -> Never {
    fputs("FAIL: \(message)\n", stderr)
    exit(1)
}

func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fail(message) }
}

func wait(_ message: String, timeout: TimeInterval = 4, _ condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    check(condition(), message)
}

@MainActor
@main struct HadesProfileShortcutsMain {
    static func main() throws {
        let python = URL(fileURLWithPath: CommandLine.arguments[1])
        let worker = URL(fileURLWithPath: CommandLine.arguments[2])
        let commandLog = worker.deletingPathExtension().appendingPathExtension("commands.jsonl")
        let defaults = InMemoryDefaults()
        let session = TrainerBackendSession(client: BackendClient(process:
            BackendProcess(executableURL: python, argumentsPrefix: ["-u"], forceKillDelay: 0.10)))
        let model = makeFixtureModel(HadesGameModule.self, session: session,
            logSink: TrainerLogSink(url: worker.deletingLastPathComponent().appendingPathComponent("test.log")),
            backendScriptURL: worker) {
            HadesTrainerModel(services: $0, defaults: defaults)
        }
        defer { session.stop(suppressTerminationError: true) }

        wait("backend ready") { model.backendAvailable && !model.busy }
        // The section projects ordinary replies without changing Profile command admission.
        let section = HadesProfileSection()
        section.isPresented = true
        func reply(_ payload: [String: Any]) throws {
            try section.applyReply(payload, applyShortcuts: { _ in .invalidLayoutVersion }, installShortcuts: {
                fail("invalid profile shortcut layout installed")
            })
        }
        try reply(["profiles": [["id": "preset-id", "name": "Preset"], ["name": "Legacy"]]])
        check(section.entries.map(\.id) == ["preset-id", "Legacy"], "Profile rows did not retain legacy IDs")
        do {
            try reply(["profiles": [["id": "missing-name"]], "shortcuts": ["_layoutVersion": "bad"]])
            fail("malformed Profile rows did not propagate the original decode error")
        } catch {
            check(section.entries.map(\.name) == ["Preset", "Legacy"] && section.warning == nil,
                  "malformed Profile rows cleared data or applied shortcuts after the failure")
        }
        try reply(["profiles": [], "shortcuts": ["_layoutVersion": "bad"]])
        check(section.entries.isEmpty && section.isPresented && section.warning?.key == "host.hotkeys.profileLayoutInvalid",
              "empty Profile rows did not clear or a shortcut warning changed presentation")
        var busyStatus = TrainerBackendStatus()
        busyStatus.error = "hades.fixture.profileError"
        busyStatus.errorArguments = ["Preset"]
        let error = HadesProfileSection.Activity(busy: true, status: busyStatus, observationIssue: nil)
        let issue = TrainerTextToken(key: "hades.fixture.otherObservationError")
        check(error.busy && error.error?.arguments == ["Preset"]
              && HadesProfileSection.Activity(busy: false, status: busyStatus, observationIssue: issue).error == issue,
              "Profile busy or error precedence changed")

        let defaultChord = HadesShortcutAction.invincibility.defaultChord
        let customChord = HotkeyChord(
            keyCode: 99,
            modifiers: HotkeyChord.controlModifier | HotkeyChord.commandModifier,
            keyLabel: "F3"
        )
        check(model.setShortcut(.invincibility, chord: customChord) == .applied, "failed to customize shortcut")
        check(model.shortcutText(.invincibility) == customChord.displayText, "custom shortcut text did not update")

        // 1. Save Profile captures the custom shortcut snapshot, and reset/load restores it.
        var saveResult: Bool?
        model.saveProfile("CustomKeys") { ok in saveResult = ok }
        wait("saveProfile did not complete") { saveResult == true && !model.busy }
        model.resetShortcuts()
        check(model.shortcutText(.invincibility) == defaultChord.displayText, "reset did not restore default")

        model.loadProfile("CustomKeys")
        wait("loadProfile did not restore shortcuts") {
            !model.busy && model.shortcutText(.invincibility) == customChord.displayText
        }
        let requests = try String(contentsOf: commandLog, encoding: .utf8)
            .split(separator: "\n")
            .compactMap { line -> [String: Any]? in
                guard let data = line.data(using: .utf8) else { return nil }
                return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            }
        let saveReq = requests.first { ($0["command"] as? String) == "save_profile" }
        let sentShortcuts = (saveReq?["params"] as? [String: Any])?["shortcuts"] as? [String: Any]
        check(sentShortcuts?["_layoutVersion"] as? Int == 1 && sentShortcuts?["invincibility"] != nil,
              "save_profile omitted versioned shortcut payload")

        // 2. Legacy Hades I Profile without shortcuts (or empty {}) leaves current bindings intact (D4).
        model.loadProfile("LegacyEmpty")
        wait("legacy load finished") { !model.busy }
        check(model.shortcutText(.invincibility) == customChord.displayText,
              "legacy Hades I Profile without shortcuts reset existing bindings")

        // 3. Unsupported future _layoutVersion warns without disturbing existing shortcuts.
        model.loadProfile("FutureLayout")
        wait("future layout warning not surfaced") {
            !model.busy && model.profileSection.warning?.key == "hades.error.profileShortcutLayoutUnsupported"
        }
        check(model.profileSection.warning?.arguments == ["9"], "wrong layout version argument")
        check(model.shortcutText(.invincibility) == customChord.displayText,
              "unsupported shortcut layout version altered active bindings")
        model.profileSection.clearWarning()
        check(model.profileSection.warning == nil, "warning did not clear")

        // 4. Legacy v1 profile shortcut keys migrate to canonical HadesShortcutAction names.
        let migratedChord = HotkeyChord(
            keyCode: 98,
            modifiers: HotkeyChord.controlModifier | HotkeyChord.commandModifier,
            keyLabel: "F5"
        )
        model.loadProfile("LegacyAliases")
        wait("legacy alias profile did not migrate") {
            !model.busy && model.shortcutText(.infiniteHealth) == migratedChord.displayText
        }

        // 5. HadesShortcutStore migrates v1/v2/v3 UserDefaults keys -> v4 atomically and preserves future versions.
        let v1Defaults = InMemoryDefaults()
        let oldFullHealthKey = "hades.shortcut." + "fullHealth"
        let canonicalInfiniteHealthKey = "hades.shortcut." + "infiniteHealth"
        v1Defaults.set(migratedChord.payload, forKey: oldFullHealthKey)
        let migratedStore = HadesShortcutStore(defaults: v1Defaults)
        check(migratedStore.chord(.infiniteHealth) == migratedChord,
              "v1 UserDefaults legacy shortcut key did not migrate")
        check(v1Defaults.object(forKey: canonicalInfiniteHealthKey) != nil,
              "migrated canonical UserDefaults shortcut key was not persisted")
        check(v1Defaults.object(forKey: oldFullHealthKey) == nil,
              "migrated legacy UserDefaults shortcut key was not cleaned up")
        check(v1Defaults.integer(forKey: HadesShortcutStore.layoutVersionKey) == HadesShortcutStore.currentLayoutVersion,
              "shortcut layout version was not bumped to v4")

        // v2 -> v4 migration preserves explicit overrides, reflows uncustomized defaults, and bumps version.
        let v2Defaults = InMemoryDefaults()
        v2Defaults.set(2, forKey: HadesShortcutStore.layoutVersionKey)
        let customFishing = HotkeyChord(keyCode: 37, modifiers: HotkeyChord.commandModifier, keyLabel: "L")
        v2Defaults.set(customFishing.payload, forKey: "hades.shortcut.generateFishing")
        let v2Migrated = HadesShortcutStore(defaults: v2Defaults)
        check(v2Migrated.chord(.generateFishing) == customFishing,
              "v2 -> v4 migration dropped custom fishing binding")
        check(v2Migrated.chord(.generateChaosGate) == HadesShortcutStore.defaultLayout()[.generateChaosGate],
              "v2 -> current migration did not reflow uncustomized action onto v5 default")
        check(v2Defaults.integer(forKey: HadesShortcutStore.layoutVersionKey) == HadesShortcutStore.currentLayoutVersion,
              "v2 -> current migration did not persist the current layout version")

        // v3 -> current migration preserves explicit overrides and assigns v5 defaults including openSellTraits and economy toggles.
        let v3Defaults = InMemoryDefaults()
        v3Defaults.set(3, forKey: HadesShortcutStore.layoutVersionKey)
        v3Defaults.set(customFishing.payload, forKey: "hades.shortcut.generateFishing")
        let v3Migrated = HadesShortcutStore(defaults: v3Defaults)
        check(v3Migrated.chord(.generateFishing) == customFishing,
              "v3 -> current migration dropped custom fishing binding")
        check(v3Migrated.chord(.openSellTraits) == HadesShortcutStore.defaultLayout()[.openSellTraits],
              "v3 -> current migration did not assign openSellTraits default")
        check(v3Migrated.chord(.moneyMultiplierEnabled) == HadesShortcutStore.defaultLayout()[.moneyMultiplierEnabled],
              "v3 -> current migration did not assign moneyMultiplierEnabled default")
        check(v3Migrated.chord(.spawnSpecial) == HadesShortcutStore.defaultLayout()[.spawnSpecial],
              "v3 -> current migration did not reflow uncustomized trailing action onto v5 default")
        check(v3Defaults.integer(forKey: HadesShortcutStore.layoutVersionKey) == HadesShortcutStore.currentLayoutVersion,
              "v3 -> current migration did not persist the current layout version")

        // v4 -> current migration preserves overrides and allocates defaults for moneyMultiplierEnabled/resourceMultiplierEnabled.
        let v4Defaults = InMemoryDefaults()
        v4Defaults.set(4, forKey: HadesShortcutStore.layoutVersionKey)
        v4Defaults.set(customFishing.payload, forKey: "hades.shortcut.generateFishing")
        let v4Migrated = HadesShortcutStore(defaults: v4Defaults)
        check(v4Migrated.chord(.generateFishing) == customFishing,
              "v4 -> current migration dropped custom fishing binding")
        check(v4Migrated.chord(.resourceMultiplierEnabled) == HadesShortcutStore.defaultLayout()[.resourceMultiplierEnabled],
              "v4 -> current migration did not assign resourceMultiplierEnabled default")
        check(v4Defaults.integer(forKey: HadesShortcutStore.layoutVersionKey) == HadesShortcutStore.currentLayoutVersion,
              "v4 -> current migration did not persist the current layout version")

        let v5Defaults = InMemoryDefaults()
        v5Defaults.set(5, forKey: HadesShortcutStore.layoutVersionKey)
        v5Defaults.set(customFishing.payload, forKey: "hades.shortcut.generateFishing")
        let v5Migrated = HadesShortcutStore(defaults: v5Defaults)
        check(v5Migrated.chord(.generateFishing) == customFishing
              && v5Migrated.chord(.autoFishing) == HadesShortcutAction.autoFishing.defaultChord
              && v5Defaults.integer(forKey: HadesShortcutStore.layoutVersionKey) == HadesShortcutStore.currentLayoutVersion,
              "v5 migration confused Generate Fishing with Auto Fishing")

        let futureDefaults = InMemoryDefaults()
        futureDefaults.set(99, forKey: HadesShortcutStore.layoutVersionKey)
        futureDefaults.set(migratedChord.payload, forKey: oldFullHealthKey)
        futureDefaults.set(customFishing.payload, forKey: "hades.shortcut.generateFishing")
        var futureStore = HadesShortcutStore(defaults: futureDefaults)
        check(!futureStore.canEdit, "a newer shortcut layout was editable")
        check(futureStore.chord(.generateFishing) == HadesShortcutStore.defaultLayout()[.generateFishing],
              "a newer shortcut layout was read as this layout")
        check(futureStore.set(.infiniteHealth, chord: HotkeyChord(keyCode: 7, modifiers: HotkeyChord.commandModifier, keyLabel: "X"))
                == .storageUnavailable, "an edit to a newer shortcut layout claimed to apply")
        check(!futureStore.reset(), "a reset of a newer shortcut layout claimed to apply")
        check(futureDefaults.integer(forKey: HadesShortcutStore.layoutVersionKey) == 99,
              "future shortcut layout version was overwritten")
        check(futureDefaults.object(forKey: oldFullHealthKey) != nil,
              "future shortcut layout store removed keys")
        check(futureDefaults.object(forKey: "hades.shortcut.generateFishing") as? [String: Any] != nil,
              "future shortcut layout store modified existing key under canWrite guard")
        check(futureDefaults.object(forKey: "hades.shortcut.infiniteHealth") == nil,
              "future shortcut layout store wrote new key under canWrite guard")

        // 6. A malformed version marker is unreadable, not an older layout:
        // nothing migrates, nothing is cleaned up, and no edit applies.
        for malformed in [NSNumber(value: true), NSNumber(value: 2.5), NSNumber(value: -1), "2" as NSString] as [Any] {
            let malformedDefaults = InMemoryDefaults()
            malformedDefaults.set(malformed, forKey: HadesShortcutStore.layoutVersionKey)
            malformedDefaults.set(migratedChord.payload, forKey: oldFullHealthKey)
            var malformedStore = HadesShortcutStore(defaults: malformedDefaults)
            check(!malformedStore.canEdit && malformedStore.chord(.infiniteHealth) == HadesShortcutStore.defaultLayout()[.infiniteHealth],
                  "malformed layout marker \(malformed) was read as a layout")
            check(malformedStore.set(.infiniteHealth, chord: customFishing) == .storageUnavailable,
                  "an edit under malformed marker \(malformed) claimed to apply")
            check(malformedDefaults.object(forKey: oldFullHealthKey) != nil
                  && malformedDefaults.object(forKey: canonicalInfiniteHealthKey) == nil
                  && (malformedDefaults.object(forKey: HadesShortcutStore.layoutVersionKey) as? NSObject)?.isEqual(malformed) == true,
                  "malformed layout marker \(malformed) admitted migration or cleanup")
        }

        // 7. The model refuses edits it cannot save and keeps the registered binding.
        let registeredText = model.shortcutText(.invincibility)
        check(model.shortcutText(.infiniteHealth) == migratedChord.displayText, "step 7 needs a customized binding")
        let storedBefore = defaults.object(forKey: "hades.shortcut.invincibility").flatMap { HotkeyChord(payload: $0) }
        defaults.set(NSNumber(value: 99), forKey: HadesShortcutStore.layoutVersionKey)
        check(model.shortcutEditingUnavailableKey == "host.hotkeys.layoutUnavailable", "editing stayed available on a newer layout")
        check(model.setShortcut(.invincibility, chord: customFishing) == .rejected(messageKey: "host.hotkeys.layoutUnavailable"),
              "the model reported an unsaved shortcut edit as applied")
        model.resetShortcuts()
        check(model.shortcutText(.invincibility) == registeredText, "a refused edit changed the registered binding")
        check(model.shortcutText(.infiniteHealth) == migratedChord.displayText, "a refused reset dropped a customized binding")
        check(defaults.object(forKey: "hades.shortcut.invincibility").flatMap { HotkeyChord(payload: $0) } == storedBefore,
              "a refused edit rewrote the stored binding")
        model.loadProfile("CustomKeys")
        wait("a Profile load onto a newer layout did not warn") {
            !model.busy && model.profileSection.warning?.key == "host.hotkeys.layoutUnavailable"
        }
        check(model.shortcutText(.invincibility) == registeredText, "a Profile load changed bindings it could not save")

        print("hades_profile_shortcuts_ok")
    }
}
'''

with tempfile.TemporaryDirectory(prefix="mgt-hades-profile-shortcuts-") as td:
    folder = Path(td)
    worker_path = folder / "worker.py"
    module_ver = json.loads((ROOT / "Modules/hades/module.json").read_text())["protocolVersion"]
    worker_path.write_text(WORKER.replace("MODULE_VERSION", str(module_ver)), encoding="utf-8")
    worker_path.with_suffix(".state.json").write_text(
        json.dumps(
            {
                "baseState": {
                    "connected": False,
                    "pid": None,
                    "heroReady": False,
                    "health": None,
                    "maxHealth": None,
                    "money": None,
                    "rerolls": None,
                    "target": None,
                },
                "profiles": {
                    "LegacyEmpty": {"shortcuts": {}},
                    "LegacyAliases": {
                        "shortcuts": {
                            "_layoutVersion": 1,
                            "fullHealth": {"keyCode": 98, "modifiers": 4352, "keyLabel": "F5"},
                        }
                    },
                    "FutureLayout": {
                        "shortcuts": {
                            "_layoutVersion": 9,
                            "invincibility": {"keyCode": 18, "modifiers": 6144, "keyLabel": "1"},
                        }
                    },
                },
            }
        ),
        encoding="utf-8",
    )

    main_path = folder / "main.swift"
    main_path.write_text(HARNESS, encoding="utf-8")
    binary = folder / "hades-profile-shortcuts"
    compile_swift_test(
        games=("hades",),
        harness_sources=[
            ROOT / "tests/fixtures/swift/TrainerBackendFixture.swift",
            ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
            main_path,
        ],
        output=binary,
        cwd=ROOT,
    )
    result = subprocess.run([str(binary), PYTHON, str(worker_path)], cwd=ROOT, text=True, capture_output=True)
    assert result.returncode == 0, result.stdout + "\n" + result.stderr
    assert "hades_profile_shortcuts_ok" in result.stdout, result.stdout
    print(result.stdout.strip())
