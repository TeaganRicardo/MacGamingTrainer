"""Core declarative cheat catalog, Swift TrainerCheatCatalog validation, and TrainerShortcutStore."""

from __future__ import annotations

import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "Backend"), str(ROOT / "tests")]

from core.cheats import (  # noqa: E402
    CheatBackendAction,
    CheatCatalog,
    CheatDefinition,
    CheatLabel,
)
from swift_test_compiler import SWIFT_CORE_MODULE, SwiftModule, compile_swift_test  # noqa: E402


def _assert_raises_value_error(fn, message: str) -> None:
    try:
        fn()
    except ValueError:
        return
    raise AssertionError(message)


valid_catalog = CheatCatalog(
    (
        CheatDefinition(
            id="infiniteHealth",
            kind="toggle",
            label=CheatLabel(zh_cn="无限生命", en="Infinite Life"),
            action=CheatBackendAction("set_feature", {"feature": "infiniteHealth"}, "value"),
            shortcut_id="infiniteHealth",
            aliases=("fullHealth",),
            default_value=False,
        ),
        CheatDefinition(
            id="gameSpeed",
            kind="value",
            label=CheatLabel(zh_cn="游戏速度", en="Game Speed"),
            action=CheatBackendAction("set_feature", {"feature": "gameSpeed"}, "value"),
            default_value=1.0,
        ),
        CheatDefinition(
            id="healthLock",
            kind="lock",
            label=CheatLabel(zh_cn="锁定生命值", en="Lock Life"),
            action=CheatBackendAction("lock_vital", {"vital": "health"}, "locked"),
        ),
        CheatDefinition(
            id="disableAll",
            kind="one_shot",
            label=CheatLabel(zh_cn="禁用全部", en="Disable All"),
            action=CheatBackendAction("disable_all"),
            shortcut_id="disableAll",
        ),
    ),
    retired_ids=("retiredToggle",),
)
assert valid_catalog.ids() == ("infiniteHealth", "gameSpeed", "healthLock", "disableAll")
assert valid_catalog.ids_for_kind("toggle") == ("infiniteHealth",)
assert valid_catalog.resolve_id("fullHealth") == "infiniteHealth"
assert valid_catalog.resolve_id("retiredToggle") is None
assert valid_catalog.definition("fullHealth").id == "infiniteHealth"
assert valid_catalog.resolve_shortcut_id("fullHealth") == "infiniteHealth"
valid_catalog.validate_commands({"set_feature", "lock_vital", "disable_all"})

assert valid_catalog.migrate_identity_map(
    {"fullHealth": True, "retiredToggle": True, "unknownKey": 5},
    defaults={"infiniteHealth": False, "gameSpeed": 1.0},
) == {"infiniteHealth": True, "gameSpeed": 1.0}

assert valid_catalog.migrate_identity_map(
    {"fullHealth": True, "infiniteHealth": False},
    defaults={"infiniteHealth": True, "gameSpeed": 1.0},
) == {"infiniteHealth": False, "gameSpeed": 1.0}

assert valid_catalog.migrate_shortcut_payload(
    {
        "_layoutVersion": 1,
        "fullHealth": {"keyCode": 19, "modifiers": 6144, "keyLabel": "2"},
        "retiredToggle": {"keyCode": 20, "modifiers": 6144, "keyLabel": "3"},
    }
) == {
    "_layoutVersion": 1,
    "infiniteHealth": {"keyCode": 19, "modifiers": 6144, "keyLabel": "2"},
}

_assert_raises_value_error(lambda: valid_catalog.validate_commands({"set_feature"}), "missing command accepted")
_assert_raises_value_error(lambda: CheatLabel(zh_cn="   ", en="Valid"), "blank zh_cn label accepted")
_assert_raises_value_error(lambda: CheatBackendAction(" "), "blank command accepted")
_assert_raises_value_error(
    lambda: CheatCatalog(
        (
            CheatDefinition("dup", "toggle", CheatLabel("a", "a"), CheatBackendAction("set_feature")),
            CheatDefinition("dup", "toggle", CheatLabel("b", "b"), CheatBackendAction("set_feature")),
        )
    ),
    "duplicate cheat id accepted",
)
_assert_raises_value_error(
    lambda: CheatCatalog(
        (CheatDefinition("badKind", "invalid", CheatLabel("a", "a"), CheatBackendAction("set_feature")),)  # type: ignore[arg-type]
    ),
    "invalid cheat kind accepted",
)
_assert_raises_value_error(
    lambda: CheatCatalog(
        (
            CheatDefinition("a", "toggle", CheatLabel("a", "a"), CheatBackendAction("set_feature"), shortcut_id="same"),
            CheatDefinition("b", "toggle", CheatLabel("b", "b"), CheatBackendAction("set_feature"), shortcut_id="same"),
        )
    ),
    "duplicate shortcut_id accepted",
)
_assert_raises_value_error(
    lambda: CheatCatalog(
        (
            CheatDefinition("a", "toggle", CheatLabel("a", "a"), CheatBackendAction("set_feature"), aliases=("b",)),
            CheatDefinition("b", "toggle", CheatLabel("b", "b"), CheatBackendAction("set_feature")),
        )
    ),
    "alias colliding with canonical id accepted",
)
_assert_raises_value_error(
    lambda: CheatCatalog(
        (
            CheatDefinition("a", "toggle", CheatLabel("a", "a"), CheatBackendAction("set_feature"), aliases=("shared",)),
            CheatDefinition("b", "toggle", CheatLabel("b", "b"), CheatBackendAction("set_feature"), aliases=("shared",)),
        )
    ),
    "duplicate alias accepted",
)
_assert_raises_value_error(
    lambda: CheatCatalog(
        (CheatDefinition("a", "toggle", CheatLabel("a", "a"), CheatBackendAction("set_feature"), aliases=("retired",)),),
        retired_ids=("retired",),
    ),
    "retired alias collision accepted",
)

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
        ], retiredIDs: ["oldRetired"])
        check(valid.resolveID("oldAlpha") == "alpha", "alias did not resolve")
        check(valid.resolveShortcutID("oldAlpha") == "alpha", "shortcut alias did not resolve")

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
