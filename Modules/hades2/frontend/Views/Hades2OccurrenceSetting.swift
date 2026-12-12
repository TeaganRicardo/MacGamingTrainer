import SwiftUI
import TrainerCore

/// Hades II's conditional occurrence setting: Native is absence of an override,
/// while 0% and 100% are explicit desired values. A one-shot Generate action
/// can share a row without sharing the preference's lifecycle.
struct Hades2OccurrenceSetting: View {
    struct ActionOwner: Equatable {
        let scopeToken: String
        let editGeneration: UInt64
    }

    @State private var editingOwner: ActionOwner?
    let title: String
    let icon: TrainerSemanticIcon
    @Binding var input: String
    let hasOverride: Bool
    let enabled: Bool
    let probabilityLabel: String
    let nativeLabel: String
    let resetLabel: String
    let probabilityHelp: String
    let onEditingChanged: (Bool) -> Void
    let onCommit: (TrainerTextField.Completion) -> String
    let onReset: () -> Void
    var generateLabel: String? = nil
    var generateShortcutText: String? = nil
    var generateHelp: String = ""
    var canGenerate: Bool = false
    var onGenerate: (() -> Void)? = nil
    let currentActionOwner: () -> ActionOwner?

    var body: some View {
        TrainerPercentageSettingRow(
            title: title,
            icon: icon,
            input: $input,
            hasOverride: hasOverride,
            enabled: enabled,
            probabilityLabel: probabilityLabel,
            nativeLabel: nativeLabel,
            resetLabel: resetLabel,
            probabilityHelp: probabilityHelp,
            onEditingChanged: { active in
                editingOwner = active ? currentActionOwner() : nil
                onEditingChanged(active)
            },
            onCommit: onCommit,
            onReset: onReset,
            actionLabel: generateLabel,
            actionShortcutText: generateShortcutText,
            actionHelp: generateHelp,
            actionEnabled: canGenerate,
            onAction: onGenerate,
            actionEditIsCurrent: { editingOwner != nil && editingOwner == currentActionOwner() }
        )
    }
}
