"""Core declarative cheat catalog, Swift TrainerCheatCatalog validation, and TrainerShortcutStore."""

from __future__ import annotations

import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tests"))

from swift_test_compiler import SWIFT_CORE_MODULE, SwiftModule, compile_swift_test  # noqa: E402


with tempfile.TemporaryDirectory(prefix="mgt-core-cheat-swift-") as td:
    root = Path(td)
    harness = """
import Foundation
import TrainerCore

enum TestAction: String, CaseIterable, Hashable {
    case infiniteHealth, infiniteMoney, disableAll
}

func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fputs("Assertion failed: \\(message)\\n", stderr)
        exit(1)
    }
}

@main
struct CoreCheatDefinitionHarness {
    static func main() throws {
        let valid = try TrainerCheatCatalog.validated(definitions: [
            TrainerCheatDefinition(
                id: "alpha",
                kind: .toggle,
                label: .key("host.alpha"),
                icon: .bolt,
                action: TrainerCheatActionSpec(command: "set_feature", valueParam: "value"),
                shortcutID: "alpha",
                aliases: ["oldAlpha"]
            ),
            TrainerCheatDefinition(id: "speed", kind: .value, label: .key("host.speed"), icon: .bolt,
                                   action: TrainerCheatActionSpec(command: "set_value", valueParam: "value")),
            TrainerCheatDefinition(id: "healthLock", kind: .lock, label: .key("host.health"), icon: .bolt,
                                   action: TrainerCheatActionSpec(command: "set_lock", valueParam: "locked")),
            TrainerCheatDefinition(id: "disable", kind: .oneShot, label: .key("host.disable"), icon: .bolt,
                                   action: TrainerCheatActionSpec(command: "disable_all")),
        ], retiredIDs: ["oldRetired"])
        check(valid.resolveID("oldAlpha") == "alpha", "alias did not resolve")
        check(valid.resolveShortcutID("oldAlpha") == "alpha", "shortcut alias did not resolve")
        check(valid.definitions.map(\\.id) == ["alpha", "speed", "healthLock", "disable"], "catalog order changed")
        check(valid.definitions(ofKind: .toggle).map(\\.id) == ["alpha"], "toggle filtering changed")
        check(valid.definition(id: "oldAlpha")?.id == "alpha", "alias definition lookup did not resolve")
        check(valid.resolveID("oldRetired") == nil && valid.resolveShortcutID("oldRetired") == nil,
              "retired identity resolved as active")
        check(valid.legacyAliasMap() == ["oldAlpha": "alpha"], "legacy mappings include unknown IDs")
        check(TrainerCheatKind(rawValue: "invalid") == nil && TrainerCheatKind.oneShot.rawValue == "one_shot",
              "wire kind acceptance changed")

        let invalidDefs = [
            TrainerCheatDefinition(
                id: "",
                kind: .toggle,
                label: .key(""),
                icon: .bolt,
                action: TrainerCheatActionSpec(command: " "),
                shortcutID: "",
                aliases: ["dupAlias", "dupAlias", "collision", "oldRetired"]
            ),
            TrainerCheatDefinition(
                id: "collision",
                kind: .value,
                label: .key("host.value"),
                icon: .bolt,
                action: TrainerCheatActionSpec(command: "set_value"),
                shortcutID: "sameShortcut",
                aliases: ["sharedAlias"]
            ),
            TrainerCheatDefinition(
                id: "collision",
                kind: .lock,
                label: .key(" "),
                icon: .bolt,
                action: TrainerCheatActionSpec(command: "lock_vital"),
                shortcutID: "sameShortcut",
                aliases: ["sharedAlias"]
            ),
        ]
        let issues = TrainerCheatCatalog.validationErrors(definitions: invalidDefs, retiredIDs: ["oldRetired"])
        check(issues.contains(.emptyID), "missing emptyID issue")
        check(issues.contains(.emptyCommand("")) && issues.contains(.emptyShortcutID("")), "missing command/shortcut validation")
        check(issues.contains(.emptyLabel("")), "missing empty label issue")
        check(issues.contains(.emptyLabel("collision")), "missing whitespace-only label issue")
        check(issues.contains(.duplicateID("collision")), "missing duplicateID issue")
        check(issues.contains(.duplicateShortcutID("sameShortcut")), "missing duplicateShortcutID issue")
        check(issues.contains(.aliasCollidesWithCanonicalID("collision")), "missing canonical alias collision")
        check(issues.contains(.retiredIDCollision("oldRetired")), "missing retired collision")
        check(issues.contains(.duplicateAlias("sharedAlias")), "missing duplicate alias issue")

        let defaults = InMemoryDefaults()
        let defaultLayout: [TestAction: HotkeyChord] = [
            .infiniteHealth: HotkeyChord(keyCode: 18, modifiers: HotkeyChord.controlModifier | HotkeyChord.optionModifier, keyLabel: "1"),
            .infiniteMoney: HotkeyChord(keyCode: 19, modifiers: HotkeyChord.controlModifier | HotkeyChord.optionModifier, keyLabel: "2"),
            .disableAll: TrainerHotkeyLayout.disableAllChord,
        ]
        var store = TrainerShortcutStore(
            orderedActions: [.infiniteHealth, .infiniteMoney, .disableAll],
            defaultLayout: defaultLayout,
            lockedActions: [.disableAll: TrainerHotkeyLayout.disableAllChord],
            storage: TrainerShortcutStorage(moduleID: "testmod", defaults: defaults)
        )
        let custom1 = HotkeyChord(keyCode: 99, modifiers: HotkeyChord.controlModifier | HotkeyChord.optionModifier, keyLabel: "F3")
        let custom2 = HotkeyChord(keyCode: 98, modifiers: HotkeyChord.controlModifier | HotkeyChord.optionModifier, keyLabel: "F5")
        let result = store.applyProfile(
            ["_layoutVersion": 1, "fullHealth": custom1.payload, "moneyNoDecrease": custom2.payload],
            legacyActionAliases: ["fullHealth": .infiniteHealth, "moneyNoDecrease": .infiniteMoney]
        )
        check(result == .applied, "valid legacy alias profile failed to apply")
        check(store.chord(.infiniteHealth) == custom1, "legacy shortcut alias did not apply")
        check(store.chord(.infiniteMoney) == custom2, "second legacy shortcut alias did not apply")
        let custom3 = HotkeyChord(keyCode: 97, modifiers: HotkeyChord.controlModifier | HotkeyChord.optionModifier, keyLabel: "F6")
        _ = store.applyProfile(
            ["_layoutVersion": 1, "moneyNoDecrease": custom2.payload, "infiniteMoney": custom3.payload],
            legacyActionAliases: ["fullHealth": .infiniteHealth, "moneyNoDecrease": .infiniteMoney]
        )
        check(store.chord(.infiniteMoney) == custom3, "canonical key did not beat legacy alias on profile import")
        check(store.applyProfile(["_layoutVersion": 99]) == .unsupportedLayoutVersion(99), "unsupported layout accepted")
        print("core_cheat_definitions_ok")
        checkCoreShortcutSemantics()
    }
}
"""
    main_swift = root / "main.swift"
    main_swift.write_text(harness, encoding="utf-8")
    binary = root / "test-cheats"
    compile_swift_test(
        modules=[
            SwiftModule(
                SWIFT_CORE_MODULE,
                [
                    ROOT / "Sources/Core/UI/TrainerSemanticIcon.swift",
                    ROOT / "Sources/Core/Cheats/TrainerCheatDefinition.swift",
                    ROOT / "Sources/Core/Input/HotkeyChord.swift",
                    ROOT / "Sources/Core/Input/TrainerShortcutStore.swift",
                ],
            ),
        ],
        harness_sources=[
            ROOT / "tests/fixtures/swift/InMemoryDefaults.swift",
            ROOT / "tests/fixtures/swift/CoreShortcutContract.swift",
            main_swift,
        ],
        output=binary,
        cwd=ROOT,
    )
    proc = subprocess.run([str(binary)], cwd=ROOT, text=True, capture_output=True)
    assert proc.returncode == 0, proc.stdout + "\n" + proc.stderr
    assert {"core_cheat_definitions_ok", "core_shortcut_semantics_ok"} <= set(proc.stdout.splitlines()), proc.stdout
    print(proc.stdout.strip())
