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
precondition(sampleStore.set(.alpha, chord: custom) == .applied)
precondition(samplePrefs.object(forKey: "sample.shortcut.alpha") != nil)
precondition(sampleStore.set(.beta, chord: custom) == .conflict(.alpha))
precondition(sampleStore.set(.alpha, chord: sampleDefaultsLayout[.alpha]!) == .applied)
precondition(samplePrefs.object(forKey: "sample.shortcut.alpha") == nil, "setting default chord should elide override")
precondition(sampleStore.set(.beta, chord: TrainerHotkeyLayout.disableAllChord) == .conflict(.disableAll),
             "locked disable-all chord must remain reserved")
precondition(sampleStore.chord(.disableAll) == TrainerHotkeyLayout.disableAllChord)

// A present malformed Profile marker is not an unversioned legacy layout.
let alternate = HotkeyChord(keyCode: 11, modifiers: HotkeyChord.commandModifier, keyLabel: "B")
precondition(sampleStore.set(.alpha, chord: custom) == .applied)
for marker: Any in [NSNull(), NSNumber(value: true), NSNumber(value: 0), NSNumber(value: 1.5), "1"] {
    precondition(sampleStore.applyProfile(["_layoutVersion": marker, "beta": alternate.payload]) != .applied,
                 "an unreadable Profile marker imported shortcuts")
    precondition(sampleStore.chord(.alpha) == custom)
    precondition(samplePrefs.object(forKey: "sample.shortcut.beta") == nil)
}
precondition(sampleStore.applyProfile(["_layoutVersion": 2, "beta": alternate.payload]) == .unsupportedLayoutVersion(2))
precondition(sampleStore.chord(.alpha) == custom)
precondition(sampleStore.applyProfile(["beta": alternate.payload]) == .applied)
precondition(sampleStore.chord(.alpha) == custom && sampleStore.chord(.beta) == alternate)

// Only a non-negative integer is a layout version; absent reads as 0.
let gatedPrefs = InMemoryDefaults()
let gatedVersionKey = "gated.shortcut.layoutVersion"
precondition(TrainerHotkeyLayout.storedLayoutVersion(in: gatedPrefs, forKey: gatedVersionKey) == 0)
let versionCases: [(Any, Int?)] = [
    (NSNumber(value: 2), 2), (NSNumber(value: true), nil), (NSNumber(value: 1.5), nil),
    (NSNumber(value: -1), nil), ("3" as NSString, nil),
]
for (value, expected) in versionCases {
    gatedPrefs.set(value, forKey: gatedVersionKey)
    precondition(TrainerHotkeyLayout.storedLayoutVersion(in: gatedPrefs, forKey: gatedVersionKey) == expected, "\(value)")
}

// A newer stored layout stays untouched, and no edit claims to apply.
gatedPrefs.set(NSNumber(value: 2), forKey: gatedVersionKey)
let futureChord = HotkeyChord(keyCode: 11, modifiers: HotkeyChord.commandModifier, keyLabel: "B")
gatedPrefs.set(futureChord.payload, forKey: "gated.shortcut.alpha")
let gatedReadable = {
    TrainerHotkeyLayout.storedLayoutVersion(in: gatedPrefs, forKey: gatedVersionKey).map { $0 <= 1 } ?? false
}
var gatedStore = TrainerShortcutStore<SampleShortcutAction>(
    orderedActions: SampleShortcutAction.allCases,
    defaultLayout: sampleDefaultsLayout,
    lockedActions: [.disableAll: TrainerHotkeyLayout.disableAllChord],
    storage: TrainerShortcutStorage(moduleID: "gated", defaults: gatedPrefs, canRead: gatedReadable, canWrite: gatedReadable)
)
precondition(!gatedStore.canEdit && gatedStore.chord(.alpha) == sampleDefaultsLayout[.alpha]!)
precondition(gatedStore.set(.alpha, chord: custom) == .storageUnavailable)
precondition(!gatedStore.reset())
precondition(gatedStore.applyProfile(["_layoutVersion": 1, "alpha": custom.payload]) == .storageUnavailable)
precondition(gatedStore.chord(.alpha) == sampleDefaultsLayout[.alpha]!, "a refused edit changed the binding")
precondition(HotkeyChord(payload: gatedPrefs.object(forKey: "gated.shortcut.alpha") as Any) == futureChord,
             "a refused edit rewrote the newer layout")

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
