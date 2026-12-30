import AppKit
import SwiftUI

/// Structured label with primary text and visually muted secondary suffixes
/// (such as native eligibility warnings or disabled refusal reasons).
package struct TrainerPopupLabel: Equatable {
    package let primary: String
    private let metadata: [String]
    private let warnings: [String]
    private let multiplicity: Int?

    /// Modules supply content; Core owns separator, warning glyph and repeated-item copy.
    package init(primary: String, metadata: [String] = [], warnings: [String] = [], multiplicity: Int? = nil) {
        self.primary = primary
        self.metadata = metadata.filter { !$0.isEmpty }
        self.warnings = warnings.filter { !$0.isEmpty }
        self.multiplicity = multiplicity.flatMap { $0 > 1 ? $0 : nil }
    }

    package func prependingMetadata(_ values: [String]) -> Self {
        Self(primary: primary, metadata: values + metadata, warnings: warnings, multiplicity: multiplicity)
    }

    private var mutedSuffixes: [String] {
        (multiplicity.map { [" ×\($0)"] } ?? [])
            + metadata.map { " · " + $0 }
            + warnings.map { " · ⚠︎ " + $0 }
    }

    package var plainText: String {
        primary + mutedSuffixes.joined()
    }

    func attributed(font: NSFont, primaryColor: NSColor?, mutedColor: NSColor) -> NSAttributedString {
        let result = NSMutableAttributedString()
        var primaryAttributes: [NSAttributedString.Key: Any] = [.font: font]
        if let primaryColor {
            primaryAttributes[.foregroundColor] = primaryColor
        }
        result.append(NSAttributedString(string: primary, attributes: primaryAttributes))
        for suffix in mutedSuffixes {
            result.append(NSAttributedString(string: suffix, attributes: [
                .font: font,
                .foregroundColor: mutedColor,
            ]))
        }
        return result
    }
}

/// Entry in a hierarchical popup selector menu (`TrainerNestedPopupButton`).
package enum TrainerPopupMenuEntry: Equatable {
    case sectionHeader(String)
    case item(id: String, label: TrainerPopupLabel, enabled: Bool, selected: Bool, toolTip: String? = nil)
    case submenu(label: TrainerPopupLabel, enabled: Bool, entries: [TrainerPopupMenuEntry])
}

/// Shared AppKit-backed pop-up selector (`NSPopUpButton` with `pullsDown = false`)
/// for selectors that need nested submenus or rich primary/muted item styling
/// while matching every sibling `Picker`'s native double-chevron (`↕`) chrome.
package struct TrainerNestedPopupButton: NSViewRepresentable {
    @Environment(\.isEnabled) private var enabled
    let title: TrainerPopupLabel
    let entries: [TrainerPopupMenuEntry]
    let menuTitle: String
    var accessibilityIdentifier: String? = nil
    let toolTip: String?
    /// Identical-looking menus may belong to a different native/default owner.
    let selectionIdentity: AnyHashable?
    let onSelect: (String) -> Void

    package init(
        title: TrainerPopupLabel,
        entries: [TrainerPopupMenuEntry],
        menuTitle: String,
        accessibilityIdentifier: String? = nil,
        toolTip: String? = nil,
        selectionIdentity: AnyHashable? = nil,
        onSelect: @escaping (String) -> Void
    ) {
        self.title = title
        self.entries = entries
        self.menuTitle = menuTitle
        self.accessibilityIdentifier = accessibilityIdentifier
        self.toolTip = toolTip
        self.selectionIdentity = selectionIdentity
        self.onSelect = onSelect
    }

    @MainActor package final class Coordinator: NSObject {
        var parent: TrainerNestedPopupButton
        var lastEntries: [TrainerPopupMenuEntry]?
        var lastMenuEnabled: Bool?
        var lastSelectionIdentity: AnyHashable?
        var currentItems = Set<ObjectIdentifier>()
        var selectedToolTip: String?
        var lastTitle: TrainerPopupLabel?
        var lastTitleFont: NSFont?
        weak var titleItem: NSMenuItem?
        let descriptionHover = TrainerPopupDescriptionHover()

        init(_ parent: TrainerNestedPopupButton) {
            self.parent = parent
        }

        @MainActor @objc func selectItem(_ sender: NSMenuItem) {
            guard lastMenuEnabled == true, sender.isEnabled, currentItems.contains(ObjectIdentifier(sender)),
                  let id = sender.representedObject as? String else { return }
            parent.onSelect(id)
        }
    }

    package func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    package func makeNSView(context: Context) -> NSPopUpButton {
        let button = TrainerPopupDescriptionButton(frame: .zero, pullsDown: false)
        button.descriptionHover = context.coordinator.descriptionHover
        context.coordinator.descriptionHover.button = button
        button.controlSize = .regular
        button.font = .systemFont(ofSize: NSFont.systemFontSize)
        button.alignment = .left
        button.lineBreakMode = .byTruncatingTail
        button.autoenablesItems = false
        button.menu?.autoenablesItems = false
        if let cell = button.cell as? NSPopUpButtonCell {
            cell.usesItemFromMenu = false
        }
        button.setContentHuggingPriority(.defaultLow, for: .horizontal)
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return button
    }

    package func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.parent = self
        context.coordinator.descriptionHover.pageVisibility = context.environment.trainerGamePageVisibility
        if button.isEnabled != enabled { button.isEnabled = enabled }
        let identifier = accessibilityIdentifier ?? menuTitle
        if button.identifier?.rawValue != identifier { button.identifier = NSUserInterfaceItemIdentifier(identifier) }
        if button.accessibilityIdentifier() != identifier { button.setAccessibilityIdentifier(identifier) }

        let enabledChanged = context.coordinator.lastMenuEnabled != enabled
        if context.coordinator.lastEntries != entries || enabledChanged
            || context.coordinator.lastSelectionIdentity != selectionIdentity {
            context.coordinator.currentItems.removeAll()
            context.coordinator.descriptionHover.reset()
            let menu = NSMenu(title: menuTitle)
            // Even a menu with no item descriptions owns the transition
            // away from the closed button's floating help panel.
            menu.delegate = context.coordinator.descriptionHover
            menu.autoenablesItems = false
            populateMenu(menu, with: entries, coordinator: context.coordinator, controlEnabled: enabled)
            // AppKit implicitly checks the first item when no top-level item
            // is selected, including when only a submenu has a selection.
            let selection = menu.items.firstIndex { $0.state == .on } ?? -1
            button.menu = menu
            if button.indexOfSelectedItem != selection { button.selectItem(at: selection) }
            context.coordinator.lastEntries = entries
            context.coordinator.lastMenuEnabled = enabled
            context.coordinator.lastSelectionIdentity = selectionIdentity
            context.coordinator.selectedToolTip = selectedToolTip(in: entries)
        }

        if button.menu?.title != menuTitle { button.menu?.title = menuTitle }

        let explicitToolTip = toolTip.flatMap { $0.isEmpty ? nil : $0 }
        let closedToolTip = explicitToolTip ?? context.coordinator.selectedToolTip
        context.coordinator.descriptionHover.closedText = closedToolTip

        guard let cell = button.cell as? NSPopUpButtonCell else { return }
        if cell.isEnabled != enabled { cell.isEnabled = enabled }
        if cell.accessibilityIdentifier() != identifier { cell.setAccessibilityIdentifier(identifier) }
        let titleFont = button.font ?? .systemFont(ofSize: NSFont.systemFontSize)
        let coordinator = context.coordinator
        // AppKit may replace the cell's title item as the menu changes.
        // Otherwise preserve it when only the callback or help changed.
        if !enabledChanged, coordinator.lastTitle == title, coordinator.lastTitleFont == titleFont,
           let item = coordinator.titleItem, item === cell.menuItem, item.isEnabled == enabled { return }
        let titleItem = NSMenuItem(title: title.plainText, action: nil, keyEquivalent: "")
        titleItem.isEnabled = enabled
        titleItem.attributedTitle = title.attributed(
            font: titleFont,
            primaryColor: enabled ? .labelColor : .disabledControlTextColor,
            mutedColor: enabled ? .secondaryLabelColor : .tertiaryLabelColor
        )
        cell.menuItem = titleItem
        coordinator.titleItem = titleItem
        coordinator.lastTitle = title
        coordinator.lastTitleFont = titleFont
    }

    package static func dismantleNSView(_ button: NSPopUpButton, coordinator: Coordinator) {
        coordinator.currentItems.removeAll()
        coordinator.descriptionHover.reset()
    }

    package func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSPopUpButton, context: Context) -> CGSize? {
        let size = (nsView as? TrainerPopupDescriptionButton)?.layoutSize ?? nsView.intrinsicContentSize
        let width = proposal.width.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? size.width
        return CGSize(width: width, height: size.height)
    }

    private func selectedToolTip(in entries: [TrainerPopupMenuEntry]) -> String? {
        for entry in entries {
            switch entry {
            case let .item(_, _, _, true, toolTip):
                if let toolTip { return toolTip }
            case let .submenu(_, _, children):
                if let toolTip = selectedToolTip(in: children) { return toolTip }
            default:
                break
            }
        }
        return nil
    }

    private func populateMenu(
        _ menu: NSMenu,
        with entries: [TrainerPopupMenuEntry],
        coordinator: Coordinator,
        controlEnabled: Bool
    ) {
        let menuFont = NSFont.menuFont(ofSize: 0)
        for entry in entries {
            switch entry {
            case let .sectionHeader(header):
                menu.addItem(.sectionHeader(title: header))
            case let .item(id, label, itemEnabled, selected, toolTip):
                let effectiveEnabled = controlEnabled && itemEnabled
                let item = TrainerPopupDescriptionItem(
                    title: label.plainText,
                    action: #selector(Coordinator.selectItem(_:)),
                    keyEquivalent: ""
                )
                item.target = coordinator
                item.representedObject = id
                coordinator.currentItems.insert(ObjectIdentifier(item))
                item.isEnabled = effectiveEnabled
                item.state = selected ? .on : .off
                item.descriptionText = toolTip
                item.toolTip = effectiveEnabled ? nil : toolTip
                item.attributedTitle = label.attributed(
                    font: menuFont,
                    primaryColor: nil,
                    mutedColor: effectiveEnabled ? .secondaryLabelColor : .tertiaryLabelColor
                )
                menu.addItem(item)
            case let .submenu(label, subEnabled, subEntries):
                let effectiveEnabled = controlEnabled && subEnabled
                let item = NSMenuItem(title: label.plainText, action: nil, keyEquivalent: "")
                item.isEnabled = effectiveEnabled
                item.attributedTitle = label.attributed(
                    font: menuFont,
                    primaryColor: nil,
                    mutedColor: effectiveEnabled ? .secondaryLabelColor : .tertiaryLabelColor
                )
                let child = NSMenu(title: label.plainText)
                child.delegate = coordinator.descriptionHover
                child.autoenablesItems = false
                populateMenu(child, with: subEntries, coordinator: coordinator, controlEnabled: effectiveEnabled)
                item.submenu = child
                menu.addItem(item)
            }
        }
    }
}
