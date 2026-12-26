import SwiftUI

package struct TrainerPickerSection<Item: Identifiable>: Identifiable {
    package let id: Int
    package let title: String
    package let items: [Item]

    package init(id: Int, title: String, items: [Item]) {
        self.id = id
        self.title = title
        self.items = items
    }
}

/// The selected item's lock, for a game that offers one on this editor.
package struct TrainerResourceLock {
    let locked: Bool
    /// Nil inherits the amount field admission (the built-in editors).
    /// Declarative locks can carry their own independent admission.
    let enabled: Bool?
    let toggle: () -> Void

    package init(locked: Bool, enabled: Bool? = nil, toggle: @escaping () -> Void) {
        self.locked = locked
        self.enabled = enabled
        self.toggle = toggle
    }
}

// Only the text field needs AppKit's native disable/suspend cycle.
// Keep catalogue construction, search and the header outside that observation.
private struct TrainerResourceDraftPause: ViewModifier {
    @Environment(\.trainerActionPause) private var pause

    func body(content: Content) -> some View {
        content.disabled(pause?.active == true)
    }
}

package struct TrainerResourceEditor<Item: Identifiable>: View where Item.ID == String {
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore
    let title: String
    let icon: TrainerSemanticIcon
    @Binding var search: String
    @Binding var selection: String
    @Binding var amount: String
    let sections: [TrainerPickerSection<Item>]
    let enabled: Bool
    let preserveDisabledDraft: Bool
    /// Nil when the game offers no lock for these items: no lock affordance.
    let lock: TrainerResourceLock?
    let searchPlaceholder: String
    let emptyLabel: String
    let itemLabel: (Item) -> String
    let identifierPrefix: String?
    let itemDescription: ((Item) -> String?)?
    let popupItemLabel: ((Item) -> TrainerPopupLabel)?
    let onCommit: (TrainerTextField.Completion) -> String
    let onEditingChanged: (Bool) -> Void

    package init(
        title: String,
        icon: TrainerSemanticIcon,
        search: Binding<String>,
        selection: Binding<String>,
        amount: Binding<String>,
        sections: [TrainerPickerSection<Item>],
        enabled: Bool,
        preserveDisabledDraft: Bool = false,
        lock: TrainerResourceLock?,
        searchPlaceholder: String = "host.resource.searchPlaceholder",
        emptyLabel: String = "host.resource.noMatches",
        identifierPrefix: String? = nil,
        itemLabel: @escaping (Item) -> String,
        popupItemLabel: ((Item) -> TrainerPopupLabel)? = nil,
        itemDescription: ((Item) -> String?)? = nil,
        onEditingChanged: @escaping (Bool) -> Void = { _ in },
        onCommit: @escaping (TrainerTextField.Completion) -> String = { $0.text }
    ) {
        self.title = title
        self.icon = icon
        self._search = search
        self._selection = selection
        self._amount = amount
        self.sections = sections
        self.enabled = enabled
        self.preserveDisabledDraft = preserveDisabledDraft
        self.lock = lock
        self.searchPlaceholder = searchPlaceholder
        self.emptyLabel = emptyLabel
        self.identifierPrefix = identifierPrefix
        self.itemLabel = itemLabel
        self.popupItemLabel = popupItemLabel
        self.itemDescription = itemDescription
        self.onEditingChanged = onEditingChanged
        self.onCommit = onCommit
    }

    @ViewBuilder
    private var optionPicker: some View {
        let hasOptions = sections.contains { !$0.items.isEmpty }
        if popupItemLabel != nil || itemDescription != nil {
            let label = popupItemLabel ?? { TrainerPopupLabel(primary: itemLabel($0)) }
            let selected = sections.lazy.flatMap(\.items).first { $0.id == selection }
            TrainerNestedPopupButton(
                title: selected.map(label)
                    ?? TrainerPopupLabel(primary: localization.presentation(emptyLabel)),
                entries: (popupItemLabel == nil && selection.isEmpty
                    ? [.item(id: "", label: TrainerPopupLabel(primary: localization.presentation(emptyLabel)),
                             enabled: true, selected: true)] : []) + sections.flatMap { section in
                    [.sectionHeader(section.title)] + section.items.map { item in
                        .item(id: item.id, label: label(item), enabled: true, selected: item.id == selection,
                              toolTip: itemDescription?(item))
                    }
                },
                menuTitle: title, accessibilityIdentifier: identifierPrefix.map { $0 + ".item" }
            ) { selection = $0 }
            .trainerPicker(.expanding, state: (popupItemLabel != nil || enabled) && hasOptions ? .interactive : .unavailable)
        } else {
            Picker(title, selection: $selection) {
                if selection.isEmpty || !hasOptions {
                    Text(localization.presentation(emptyLabel)).tag("")
                }
                ForEach(sections) { section in
                    Section(header: Text(section.title)) {
                        ForEach(section.items) { item in
                            Text(itemLabel(item)).tag(item.id)
                        }
                    }
                }
            }
            .labelsHidden()
            .trainerPicker(.expanding, state: enabled && hasOptions ? .interactive : .unavailable)
        }
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: theme.sectionSpacing) {
            HStack {
                // Same icon treatment as every other functional row: the icon
                // carries this editor's on/off state instead of a fixed accent.
                TrainerIconLabel(
                    title: title,
                    icon: icon,
                    tint: enabled ? theme.accent : theme.inactive,
                    emphasized: enabled
                )
                Spacer()
                TrainerSearchField(
                    text: $search,
                    placeholder: localization.presentation(searchPlaceholder),
                    clearLabel: localization.localized("host.search.clear"),
                    identifier: identifierPrefix.map { $0 + ".search" }
                )
                .frame(width: theme.panelSearchWidth)
            }

            HStack(spacing: theme.rowContentSpacing) {
                optionPicker

                TrainerNumberField(
                    text: $amount,
                    placeholder: "host.amount",
                    accessibilityIdentifier: identifierPrefix.map { $0 + ".amount" },
                    width: theme.resourceFieldWidth,
                    enabled: enabled && !selection.isEmpty,
                    onEditingChanged: onEditingChanged,
                    onCommit: onCommit
                )
                .modifier(TrainerResourceDraftPause())
                .environment(\.trainerPreserveDisabledDraft, preserveDisabledDraft)
                .id(selection)

                if let lock {
                    TrainerLockButton(
                        title: title,
                        locked: lock.locked,
                        enabled: (lock.enabled ?? enabled) && !selection.isEmpty,
                        accessibilityIdentifier: identifierPrefix.map { $0 + ".lock" },
                        action: lock.toggle
                    )
                }
            }
        }
    }
}

package struct TrainerGroupedOptionPicker<Item: Identifiable>: View where Item.ID == String {
    let title: String?
    let icon: TrainerSemanticIcon?
    let pickerLabel: String
    @Environment(\.trainerTheme) private var theme
    @Binding var selection: String
    let sections: [TrainerPickerSection<Item>]
    let enabled: Bool
    var actionEnabled: Bool? = nil
    var inline: Bool = false
    let emptyLabel: String
    let actionTitle: String
    let shortcutText: String?
    let itemLabel: (Item) -> String
    let itemDescription: ((Item) -> String?)?
    let actionHelp: String?
    let onAction: (String) -> Void

    package init(title: String?, icon: TrainerSemanticIcon?, pickerLabel: String, selection: Binding<String>, sections: [TrainerPickerSection<Item>], enabled: Bool, actionEnabled: Bool? = nil, inline: Bool = false, emptyLabel: String, actionTitle: String, shortcutText: String?, itemLabel: @escaping (Item) -> String, itemDescription: ((Item) -> String?)? = nil, actionHelp: String? = nil, onAction: @escaping (String) -> Void) {
        self.title = title
        self.icon = icon
        self.pickerLabel = pickerLabel
        self._selection = selection
        self.sections = sections
        self.enabled = enabled
        self.actionEnabled = actionEnabled
        self.inline = inline
        self.emptyLabel = emptyLabel
        self.actionTitle = actionTitle
        self.shortcutText = shortcutText
        self.itemLabel = itemLabel
        self.itemDescription = itemDescription
        self.actionHelp = actionHelp
        self.onAction = onAction
    }

    private var allItems: [Item] { sections.flatMap(\.items) }
    private var actionAvailable: Bool {
        enabled && (actionEnabled ?? true) && allItems.contains { $0.id == selection }
    }

    /// The row title uses the same on/off treatment as every other feature row:
    /// the icon and its emphasis describe whether this row's action is live.
    private var state: TrainerFeatureControlState {
        TrainerFeatureControlState(
            isOn: actionAvailable,
            isInteractive: actionAvailable,
            canEditValue: actionAvailable,
            opacity: 1,
            indicatorColor: actionAvailable ? theme.accent : theme.inactive,
            helpText: "",
            isWarning: false
        )
    }

    @ViewBuilder
    private var titleLabel: some View {
        if let title, let icon {
            TrainerIconLabel(title: title, icon: icon, tint: state.indicatorColor, emphasized: state.isOn)
        }
    }

    @ViewBuilder
    private var optionPicker: some View {
        if let itemDescription {
            let selected = allItems.first { $0.id == selection }
            TrainerNestedPopupButton(
                title: TrainerPopupLabel(primary: selected.map(itemLabel) ?? emptyLabel),
                entries: (selection.isEmpty
                    ? [.item(id: "", label: TrainerPopupLabel(primary: emptyLabel),
                             enabled: true, selected: true)] : []) + sections.flatMap { section in
                    [.sectionHeader(section.title)] + section.items.map { item in
                        .item(id: item.id, label: TrainerPopupLabel(primary: itemLabel(item)),
                              enabled: true, selected: item.id == selection, toolTip: itemDescription(item))
                    }
                },
                menuTitle: pickerLabel
            ) { selection = $0 }
            .trainerPicker(inline ? .rowAction : .expanding, state: enabled && !allItems.isEmpty ? .interactive : .unavailable)
        } else {
            Picker(pickerLabel, selection: $selection) {
                if selection.isEmpty || allItems.isEmpty {
                    Text(emptyLabel).tag("")
                }
                ForEach(sections) { section in
                    Section(header: Text(section.title)) {
                        ForEach(section.items) { item in
                            Text(itemLabel(item)).tag(item.id)
                        }
                    }
                }
            }
            .labelsHidden()
            .trainerPicker(inline ? .rowAction : .expanding, state: enabled && !allItems.isEmpty ? .interactive : .unavailable)
        }
    }

    @ViewBuilder
    private var actionControls: some View {
        TrainerShortcutBadgeSlot(text: shortcutText)
        TrainerSecondaryActionButton(
            title: actionTitle,
            enabled: actionAvailable,
            widthRole: .compactRow,
            helpText: actionHelp
        ) {
            guard actionAvailable else { return }
            onAction(selection)
        }
    }

    package var body: some View {
        Group {
            if inline {
                if let title, let icon {
                    TrainerLabeledControlRow(title: title, icon: icon, tint: state.indicatorColor,
                                             emphasized: state.isOn, helpText: actionHelp ?? "", layout: .pickerAction) {
                        optionPicker
                        actionControls
                    }
                } else {
                    TrainerRow {
                        HStack(spacing: theme.rowContentSpacing) {
                            optionPicker
                            actionControls
                        }
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: title == nil ? 0 : theme.sectionSpacing) {
                    titleLabel
                    HStack(spacing: theme.rowContentSpacing) {
                        optionPicker
                        actionControls
                    }
                }
            }
        }
    }
}
