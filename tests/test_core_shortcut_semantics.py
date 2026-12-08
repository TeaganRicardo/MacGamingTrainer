"""Portable Swift contract for Core HotkeyChord and TrainerShortcutStore."""

from pathlib import Path
import shutil
import subprocess
import tempfile

from swift_test_compiler import SWIFT_CORE_MODULE, SwiftModule, compile_swift_test

ROOT = Path(__file__).resolve().parents[1]
swiftc = shutil.which("swiftc")
if not swiftc:
    raise SystemExit("swiftc required for Core shortcut semantics test")

HARNESS = r"""
import Foundation

precondition(HotkeyChord.defaultShortcut(index: 9)?.displayText == "⌃⌥0")
precondition(HotkeyChord.defaultShortcut(index: 10)?.displayText == "⌃⌥Q")
precondition(HotkeyChord.defaultShortcut(index: 35)?.displayText == "⌃⌥M")
precondition(HotkeyChord.defaultShortcut(index: 36)?.displayText == "⌃⌥⇧1")
precondition(HotkeyChord.defaultShortcut(index: 72)?.displayText == "⌃⌥⌘1")
precondition(HotkeyChord.defaultShortcut(index: 108)?.displayText == "⌃⌥⇧⌘1")
precondition(HotkeyChord.defaultShortcut(index: HotkeyChord.defaultShortcutCapacity - 1)?.displayText == "⌃⌥⇧⌘M")
precondition(HotkeyChord.defaultShortcut(index: HotkeyChord.defaultShortcutCapacity) == nil)
let generatedDefaults = (0..<HotkeyChord.defaultShortcutCapacity).compactMap(HotkeyChord.defaultShortcut(index:))
precondition(Set(generatedDefaults.map { "\($0.keyCode):\($0.modifiers)" }).count == HotkeyChord.defaultShortcutCapacity)

enum SampleShortcutAction: String, CaseIterable, Hashable {
    case alpha, beta, disableAll
}

let sampleDefaultsLayout = TrainerHotkeyLayout.defaultLayout(
    orderedActions: SampleShortcutAction.allCases,
    dedicated: [.disableAll: TrainerHotkeyLayout.disableAllChord]
)
let samplePrefs = InMemoryDefaults()
var sampleStore = TrainerShortcutStore<SampleShortcutAction>(
    orderedActions: SampleShortcutAction.allCases,
    defaultLayout: sampleDefaultsLayout,
    lockedActions: [.disableAll: TrainerHotkeyLayout.disableAllChord],
    storage: TrainerShortcutStorage(
        moduleID: "sample",
        defaults: samplePrefs
    )
)
let custom = HotkeyChord(keyCode: 8, modifiers: HotkeyChord.commandModifier, keyLabel: "C")
precondition(sampleStore.set(.alpha, chord: custom) == nil)
precondition(samplePrefs.object(forKey: "sample.shortcut.alpha") != nil)
precondition(sampleStore.set(.beta, chord: custom) == .alpha)
precondition(sampleStore.set(.alpha, chord: sampleDefaultsLayout[.alpha]!) == nil)
precondition(samplePrefs.object(forKey: "sample.shortcut.alpha") == nil, "setting default chord should elide override")
precondition(sampleStore.set(.beta, chord: TrainerHotkeyLayout.disableAllChord) == .disableAll,
             "locked disable-all chord must remain reserved")
precondition(sampleStore.chord(.disableAll) == TrainerHotkeyLayout.disableAllChord)

print("core_shortcut_semantics_ok")
"""

with tempfile.TemporaryDirectory(prefix="mgt-core-shortcut-") as td:
    main = Path(td) / "main.swift"
    main.write_text(HARNESS, encoding="utf-8")
    binary = Path(td) / "core-shortcut-test"
    compile_swift_test(
        modules=[
            SwiftModule(
                SWIFT_CORE_MODULE,
                [
                    ROOT / "Sources/Core/Input/HotkeyChord.swift",
                    ROOT / "Sources/Core/Input/TrainerShortcutStore.swift",
                ],
            ),
        ],
        harness_sources=[ROOT / "tests/fixtures/swift/InMemoryDefaults.swift", main],
        output=binary,
        flags=(),
        swiftc=swiftc,
        cwd=ROOT,
    )
    subprocess.run([str(binary)], check=True)
