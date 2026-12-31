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

    package var plainText: String {
        var text = primary
        if let multiplicity { text += " ×\(multiplicity)" }
        for value in metadata { text += " · " + value }
        for value in warnings { text += " · ⚠︎ " + value }
        return text
    }

    /// The menu and its attributed title use the same string. Every suffix
    /// has the same styling, regardless of the number of notes or warnings.
    fileprivate func attributed(_ text: String, font: NSFont, primaryColor: NSColor?, mutedColor: NSColor) -> NSAttributedString {
        var attributes: [NSAttributedString.Key: Any] = [.font: font]
        if let primaryColor { attributes[.foregroundColor] = primaryColor }
        let result = NSMutableAttributedString(string: text, attributes: attributes)
        let start = primary.utf16.count
        if start < result.length {
            result.addAttribute(.foregroundColor, value: mutedColor, range: NSRange(location: start, length: result.length - start))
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
        // Only controls created here with an unavailable empty menu may share
        // the first measurement. The native cell verifies the final styling.
        button.canShareInitialPlaceholder = !enabled && entries.isEmpty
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
        let coordinator = context.coordinator
        coordinator.parent = self
        coordinator.descriptionHover.pageVisibility = context.environment.trainerGamePageVisibility
        if button.isEnabled != enabled { button.isEnabled = enabled }
        let identifier = accessibilityIdentifier ?? menuTitle
        if button.identifier?.rawValue != identifier { button.identifier = NSUserInterfaceItemIdentifier(identifier) }
        if button.accessibilityIdentifier() != identifier { button.setAccessibilityIdentifier(identifier) }

        let enabledChanged = coordinator.lastMenuEnabled != enabled
        let sameOwner = coordinator.lastSelectionIdentity == selectionIdentity
        if !sameOwner || enabledChanged || coordinator.lastEntries != entries {
            // A shared value can mark multiple rows. Selecting a new first
            // match in place would make AppKit uncheck the previous one.
            let checked = entries.indices.filter {
                if case .item(_, _, _, true, _) = entries[$0] { return true }
                return false
            }
            // Keep the native menu and its layout when only checkmarks move.
            // During tracking, leave AppKit's snapshot intact and retire its
            // senders just as we do for an owner or content change.
            if !sameOwner || enabledChanged || checked.count > 1 || coordinator.descriptionHover.isTrackingMenu
                || !updateSelection(in: button.menu, from: coordinator.lastEntries) {
                coordinator.currentItems.removeAll()
                let menu = NSMenu(title: menuTitle)
                menu.delegate = coordinator.descriptionHover
                menu.autoenablesItems = false
                populateMenu(menu, with: entries, coordinator: coordinator, controlEnabled: enabled)
                button.menu = menu
            }
            coordinator.descriptionHover.reset()
            // AppKit implicitly checks the first item when no top-level item
            // is selected, including when only a submenu has a selection.
            let selection = checked.first ?? -1
            if button.indexOfSelectedItem != selection { button.selectItem(at: selection) }
            coordinator.lastEntries = entries
            coordinator.lastMenuEnabled = enabled
            coordinator.lastSelectionIdentity = selectionIdentity
            coordinator.selectedToolTip = selectedToolTip(in: entries)
        }

        if button.menu?.title != menuTitle { button.menu?.title = menuTitle }

        let explicitToolTip = toolTip.flatMap { $0.isEmpty ? nil : $0 }
        coordinator.descriptionHover.closedText = explicitToolTip ?? coordinator.selectedToolTip

        guard let cell = button.cell as? NSPopUpButtonCell else { return }
        if cell.isEnabled != enabled { cell.isEnabled = enabled }
        if cell.accessibilityIdentifier() != identifier { cell.setAccessibilityIdentifier(identifier) }
        let titleFont = button.font ?? .systemFont(ofSize: NSFont.systemFontSize)
        // AppKit may replace the cell's title item as the menu changes.
        // Otherwise preserve it when only the callback or help changed.
        if !enabledChanged, coordinator.lastTitle == title, coordinator.lastTitleFont == titleFont,
           let item = coordinator.titleItem, item === cell.menuItem, item.isEnabled == enabled { return }
        let text = title.plainText
        let titleItem = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        titleItem.isEnabled = enabled
        titleItem.attributedTitle = title.attributed(
            text, font: titleFont,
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

    private func updateSelection(in menu: NSMenu?, from previous: [TrainerPopupMenuEntry]?) -> Bool {
        // Validate the whole tree before touching a native item. Even the
        // final row can invalidate an otherwise matching selection change.
        var changes: [(NSMenuItem, NSControl.StateValue)] = []
        func compare(_ menu: NSMenu, _ old: [TrainerPopupMenuEntry], _ new: [TrainerPopupMenuEntry]) -> Bool {
            guard old.count == new.count, menu.numberOfItems == new.count else { return false }
            for i in new.indices where old[i] != new[i] {
                guard let item = menu.item(at: i) else { return false }
                switch (old[i], new[i]) {
                case let (.item(id, label, enabled, _, help), .item(nextID, nextLabel, nextEnabled, selected, nextHelp))
                    where id.utf8.elementsEqual(nextID.utf8) && label == nextLabel && enabled == nextEnabled && help == nextHelp:
                    changes.append((item, selected ? .on : .off))
                case let (.submenu(label, enabled, children), .submenu(nextLabel, nextEnabled, nextChildren))
                    where label == nextLabel && enabled == nextEnabled:
                    guard let child = item.submenu, compare(child, children, nextChildren) else { return false }
                default: return false
                }
            }
            return true
        }
        guard let menu, let previous, compare(menu, previous, entries) else { return false }
        for (item, state) in changes where item.state != state { item.state = state }
        return true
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
                let text = label.plainText
                let item = TrainerPopupDescriptionItem(
                    title: text,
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
                    text, font: menuFont,
                    primaryColor: nil,
                    mutedColor: effectiveEnabled ? .secondaryLabelColor : .tertiaryLabelColor
                )
                menu.addItem(item)
            case let .submenu(label, subEnabled, subEntries):
                let effectiveEnabled = controlEnabled && subEnabled
                let text = label.plainText
                let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
                item.isEnabled = effectiveEnabled
                item.attributedTitle = label.attributed(
                    text, font: menuFont,
                    primaryColor: nil,
                    mutedColor: effectiveEnabled ? .secondaryLabelColor : .tertiaryLabelColor
                )
                let child = NSMenu(title: text)
                child.delegate = coordinator.descriptionHover
                child.autoenablesItems = false
                populateMenu(child, with: subEntries, coordinator: coordinator, controlEnabled: effectiveEnabled)
                item.submenu = child
                menu.addItem(item)
            }
        }
    }
}
