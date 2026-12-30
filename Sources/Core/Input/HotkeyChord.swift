import CoreFoundation
import Foundation

/// Serializable global-hotkey identity. Modifier bit values intentionally match
/// Carbon's EventModifiers so the data layer stays Foundation-only.
package struct HotkeyChord: Equatable {
    static let commandModifier: UInt32 = 1 << 8
    static let shiftModifier: UInt32 = 1 << 9
    package static let optionModifier: UInt32 = 1 << 11
    package static let controlModifier: UInt32 = 1 << 12
    static let supportedModifierMask = commandModifier | shiftModifier | optionModifier | controlModifier

    let keyCode: UInt32
    let modifiers: UInt32
    let keyLabel: String

    // macOS virtual key codes whose events carry a control character,
    // a private function-key scalar, or no text at all.
    static let specialLabels: [UInt32: String] = [
        36: "↩", 48: "⇥", 49: "Space", 51: "⌫", 71: "⌧", 76: "⌤", 117: "⌦",
        114: "Help", 115: "↖", 116: "⇞", 119: "↘", 121: "⇟",
        123: "←", 124: "→", 125: "↓", 126: "↑",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
        98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
        105: "F13", 107: "F14", 113: "F15", 106: "F16",
        64: "F17", 79: "F18", 80: "F19", 90: "F20",
    ]

    package var displayText: String {
        var prefix = ""
        if modifiers & Self.controlModifier != 0 { prefix += "⌃" }
        if modifiers & Self.optionModifier != 0 { prefix += "⌥" }
        if modifiers & Self.shiftModifier != 0 { prefix += "⇧" }
        if modifiers & Self.commandModifier != 0 { prefix += "⌘" }
        return prefix + keyLabel
    }

    package var payload: [String: Any] {
        ["keyCode": Int(keyCode), "modifiers": Int(modifiers), "keyLabel": keyLabel]
    }

    package init(keyCode: UInt32, modifiers: UInt32, keyLabel: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.keyLabel = keyLabel
    }

    package init?(payload: Any) {
        // Foundation bridges Boolean fields to NSNumber. Treating false as
        // zero modifiers would turn a malformed chord into a plain key.
        func integer(_ value: Any?) -> Int? {
            guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            return Int(exactly: number)
        }
        guard let row = payload as? [String: Any],
              let keyCode = integer(row["keyCode"]), (0...65535).contains(keyCode),
              let rawModifiers = integer(row["modifiers"]), rawModifiers >= 0, rawModifiers <= Int(UInt32.max),
              let stored = row["keyLabel"] as? String,
              !stored.isEmpty, stored.count <= 16 else { return nil }
        let modifiers = UInt32(rawModifiers)
        guard modifiers & ~Self.supportedModifierMask == 0 else { return nil }
        // Earlier captures saved NSEnterCharacter for keypad Enter. Recover
        // that exact pair and old function-key labels without accepting
        // arbitrary control characters or rewriting the user's preferences.
        let legacyEnter = keyCode == 76 && stored == "\u{3}"
        let legacyFunction = stored.unicodeScalars.count == 1
            && stored.unicodeScalars.allSatisfy { (0xF700...0xF7FF).contains($0.value) }
        let keyLabel = legacyEnter || legacyFunction ? Self.specialLabels[UInt32(keyCode)] ?? stored : stored
        guard keyLabel.unicodeScalars.allSatisfy({ $0.value >= 32 }) else { return nil }
        self.init(keyCode: UInt32(keyCode), modifiers: modifiers, keyLabel: keyLabel)
    }

    private static let defaultKeys: [(keyCode: UInt32, label: String)] = [
        (18, "1"), (19, "2"), (20, "3"), (21, "4"), (23, "5"),
        (22, "6"), (26, "7"), (28, "8"), (25, "9"), (29, "0"),
        // Letters follow the physical keyboard rows (QWERTY order) so the
        // sequence stays predictable for muscle memory, not alphabetised.
        (12, "Q"), (13, "W"), (14, "E"), (15, "R"), (17, "T"), (16, "Y"),
        (32, "U"), (34, "I"), (31, "O"), (35, "P"),
        (0, "A"), (1, "S"), (2, "D"), (3, "F"), (5, "G"), (4, "H"),
        (38, "J"), (40, "K"), (37, "L"),
        (6, "Z"), (7, "X"), (8, "C"), (9, "V"), (11, "B"), (45, "N"), (46, "M"),
    ]

    /// Active allocation uses 1–9, 0, then letters in the first modifier layer.
    /// Later actions automatically use modifier layers rather than requiring
    /// another manually maintained key list.
    private static let defaultModifierLayers: [UInt32] = [
        controlModifier | optionModifier,
        controlModifier | optionModifier | shiftModifier,
        controlModifier | optionModifier | commandModifier,
        controlModifier | optionModifier | shiftModifier | commandModifier,
    ]

    static var defaultShortcutCapacity: Int {
        defaultKeys.count * defaultModifierLayers.count
    }

    /// Derived default allocation for the ordered action registry.
    static func defaultShortcut(index: Int) -> HotkeyChord? {
        guard index >= 0, index < defaultShortcutCapacity else { return nil }
        let layer = index / defaultKeys.count
        let key = defaultKeys[index % defaultKeys.count]
        return HotkeyChord(
            keyCode: key.keyCode,
            modifiers: defaultModifierLayers[layer],
            keyLabel: key.label
        )
    }

    package static func controlOptionDigit(_ digit: Int) -> HotkeyChord? {
        let keycodes: [Int: UInt32] = [0:29, 1:18, 2:19, 3:20, 4:21, 5:23, 6:22, 7:26, 8:28, 9:25]
        guard let keyCode = keycodes[digit] else { return nil }
        return HotkeyChord(
            keyCode: keyCode,
            modifiers: controlModifier | optionModifier,
            keyLabel: String(digit)
        )
    }
}


/// Shared physical-key reservation and visible-order allocation. Modules own
/// action identities, persistence and migrations; Core owns this pure policy.
package enum TrainerHotkeyLayout {
    package static let decreaseSpeedChord = HotkeyChord(
        keyCode: 27, modifiers: HotkeyChord.controlModifier | HotkeyChord.optionModifier, keyLabel: "−")
    package static let increaseSpeedChord = HotkeyChord(
        keyCode: 24, modifiers: HotkeyChord.controlModifier | HotkeyChord.optionModifier, keyLabel: "+")

    package static let disableAllChord = HotkeyChord(
        keyCode: 51,
        modifiers: HotkeyChord.controlModifier | HotkeyChord.optionModifier,
        keyLabel: "⌫"
    )

    package struct PhysicalKey: Hashable {
        let keyCode: UInt32
        let modifiers: UInt32
    }

    package static func identity(_ chord: HotkeyChord) -> PhysicalKey {
        PhysicalKey(keyCode: chord.keyCode, modifiers: chord.modifiers)
    }

    package static func sameKeys(_ lhs: HotkeyChord, _ rhs: HotkeyChord) -> Bool {
        identity(lhs) == identity(rhs)
    }

    package static func isDisableAllChord(_ chord: HotkeyChord) -> Bool {
        sameKeys(chord, disableAllChord)
    }

    package static func defaultLayout<Action: Hashable>(
        orderedActions: [Action], dedicated: [Action: HotkeyChord]
    ) -> [Action: HotkeyChord] {
        var result = dedicated
        var used = Set(dedicated.values.map(identity))
        var slot = 0
        for action in orderedActions where result[action] == nil {
            while slot < HotkeyChord.defaultShortcutCapacity {
                guard let candidate = HotkeyChord.defaultShortcut(index: slot) else { break }
                slot += 1
                if used.insert(identity(candidate)).inserted {
                    result[action] = candidate
                    break
                }
            }
        }
        return result
    }

    /// A null slot consumes its physical chord but is not registered as an action.
    package static func explicitLayout<Action: Hashable>(
        slots: [Action?], dedicated: [Action: HotkeyChord],
        onVacancy: (HotkeyChord) -> Void = { _ in }
    ) -> [Action: HotkeyChord] {
        var result = dedicated
        var used = Set(dedicated.values.map(identity))
        var slot = 0
        for action in slots {
            if let action, dedicated[action] != nil { continue }
            while let chord = HotkeyChord.defaultShortcut(index: slot) {
                slot += 1
                guard used.insert(identity(chord)).inserted else { continue }
                if let action { result[action] = chord } else { onVacancy(chord) }
                break
            }
        }
        return result
    }

    package static func resolvedLayout<Action: Hashable>(
        orderedActions: [Action], defaults: [Action: HotkeyChord],
        overrides: [Action: HotkeyChord], locked: [Action: HotkeyChord], vacancies: [HotkeyChord] = []
    ) -> [Action: HotkeyChord] {
        var result = locked
        var used = Set(locked.values.map(identity))
        for action in orderedActions where result[action] == nil {
            if let value = overrides[action], used.insert(identity(value)).inserted {
                result[action] = value
            }
        }

        // Keep every unaffected default before moving a displaced action.
        // An early collision must not move the rest of the player's keys.
        var displaced = ArraySlice<Action>()
        for action in orderedActions where result[action] == nil {
            if let value = defaults[action], used.insert(identity(value)).inserted {
                result[action] = value
            } else {
                displaced.append(action)
            }
        }
        guard !displaced.isEmpty else { return result }
        let gaps = Set(vacancies.map(identity))
        var index = 0
        while let candidate = HotkeyChord.defaultShortcut(index: index) {
            index += 1
            let key = identity(candidate)
            guard !gaps.contains(key), !used.contains(key) else { continue }
            result[displaced.removeFirst()] = candidate
            if displaced.isEmpty { return result }
        }
        // Even an entirely declared bank can lose a key to a custom
        // speed binding. Use a vacancy only if there is no other free key.
        for gap in vacancies where used.insert(identity(gap)).inserted {
            result[displaced.removeFirst()] = gap
            if displaced.isEmpty { break }
        }
        return result
    }
}
