import AppKit
import Observation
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
    /// Read when the menu opens, while it is open and for a pick. The closed control shows none of it.
    let entries: @MainActor () -> [TrainerPopupMenuEntry]
    let menuTitle: String
    var accessibilityIdentifier: String? = nil
    /// Shown on the closed control: why it cannot be used, or what the selected item does.
    let toolTip: String?
    /// Identical-looking menus may belong to a different native/default owner.
    let selectionIdentity: AnyHashable?
    let onSelect: (String) -> Void

    package init(
        title: TrainerPopupLabel,
        entries: @autoclosure @escaping @MainActor () -> [TrainerPopupMenuEntry],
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

    /// Owns the native menu, which has the button's lifetime. Its items belong to one
    /// owner: a new owner, or a control that was disabled, retires them for good.
    @MainActor package final class Coordinator: NSObject {
        fileprivate var parent: TrainerNestedPopupButton
        fileprivate var enabled = true
        fileprivate let descriptionHover = TrainerPopupDescriptionHover()
        fileprivate weak var button: TrainerPopupDescriptionButton? {
            didSet {
                descriptionHover.button = button
                NotificationCenter.default.removeObserver(self, name: NSPopUpButton.willPopUpNotification, object: nil)
                guard let button else { return }
                NotificationCenter.default.addObserver(self, selector: #selector(menuWillPopUp),
                                                       name: NSPopUpButton.willPopUpNotification, object: button)
            }
        }
        /// What the menu's items show. Nil when the next opening has to make new ones.
        private var shown: [TrainerPopupMenuEntry]?
        private var currentItems = Set<ObjectIdentifier>()
        private var reading = 0
        private var lastTitle: TrainerPopupLabel?
        private var lastTitleFont: NSFont?
        private weak var titleItem: NSMenuItem?

        init(_ parent: TrainerNestedPopupButton) {
            self.parent = parent
        }

        @objc package func selectItem(_ sender: NSMenuItem) {
            // The menu can have been open for a while. Only what it would offer now can be picked.
            guard enabled, sender.isEnabled, currentItems.contains(ObjectIdentifier(sender)),
                  let id = sender.representedObject as? String,
                  Self.latest(id, in: parent.entries())?.enabled == true else { return }
            parent.onSelect(id)
        }

        /// AppKit places the menu by its selected item right after this. Its
        /// delegate is asked later, when the place is already decided.
        @objc private func menuWillPopUp(_ notification: Notification) {
            guard let button, let menu = button.menu else { return }
            let entries = read()
            if let shown, menu.numberOfItems == shown.count, Self.sameItems(shown, entries) {
                update(menu, from: shown, to: entries, enabled: enabled)
            } else {
                menu.removeAllItems()
                currentItems.removeAll()
                populate(menu, with: entries, enabled: enabled)
            }
            shown = entries
            // AppKit implicitly checks the first item when no top-level item is selected, and a click
            // checks the clicked one. It also unchecks the one before, but a shared value can mark several.
            let selection = entries.firstIndex { if case .item(_, _, _, true, _) = $0 { true } else { false } } ?? -1
            if button.indexOfSelectedItem != selection { button.selectItem(at: selection) }
            check(menu, entries)
            applyTitle()
        }

        /// An open menu keeps its items and their places, because the pointer is on one of them.
        fileprivate func refreshOpenMenu() {
            guard descriptionHover.isMenuOpen, let menu = button?.menu, let old = shown else { return }
            let entries = read()
            guard entries != old else { return }
            if Self.sameItems(old, entries) {
                update(menu, from: old, to: entries, enabled: enabled)
                check(menu, entries)
                shown = entries
            } else {
                // Other items can only be shown by the next opening.
                keep(menu, asIn: entries)
                shown = nil
            }
            descriptionHover.itemsChanged()
        }

        fileprivate func retire() {
            currentItems.removeAll()
            shown = nil
            descriptionHover.reset()
        }

        /// The entries, and one more look if what they were made of changes while the menu is open.
        private func read() -> [TrainerPopupMenuEntry] {
            reading &+= 1
            let current = reading
            return withObservationTracking(parent.entries) { [weak self] in
                // Called before the change.
                DispatchQueue.main.async {
                    guard let self, self.reading == current else { return }
                    self.refreshOpenMenu()
                }
            }
        }

        fileprivate func applyTitle() {
            guard let button, let cell = button.cell as? NSPopUpButtonCell else { return }
            let titleFont = button.font ?? .systemFont(ofSize: NSFont.systemFontSize)
            // AppKit may replace the cell's title item as the menu changes.
            // Otherwise preserve it when only the callback or help changed.
            if lastTitle == parent.title, lastTitleFont == titleFont,
               let titleItem, titleItem === cell.menuItem, titleItem.isEnabled == enabled { return }
            let text = parent.title.plainText
            let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
            item.isEnabled = enabled
            item.attributedTitle = parent.title.attributed(
                text, font: titleFont,
                primaryColor: enabled ? .labelColor : .disabledControlTextColor,
                mutedColor: enabled ? .secondaryLabelColor : .tertiaryLabelColor
            )
            cell.menuItem = item
            titleItem = item
            lastTitle = parent.title
            lastTitleFont = titleFont
        }

        // MARK: Items

        private static func sameItems(_ old: [TrainerPopupMenuEntry], _ new: [TrainerPopupMenuEntry]) -> Bool {
            old.count == new.count && zip(old, new).allSatisfy {
                switch ($0, $1) {
                case (.sectionHeader, .sectionHeader): true
                case let (.item(old, _, _, _, _), .item(new, _, _, _, _)): old.utf8.elementsEqual(new.utf8)
                case let (.submenu(_, _, old), .submenu(_, _, new)): sameItems(old, new)
                default: false
                }
            }
        }

        private static func latest(_ id: String, in entries: [TrainerPopupMenuEntry],
                                   enabled: Bool = true) -> (entry: TrainerPopupMenuEntry, enabled: Bool)? {
            for entry in entries {
                switch entry {
                case let .item(other, _, itemEnabled, _, _) where other.utf8.elementsEqual(id.utf8):
                    return (entry, enabled && itemEnabled)
                case let .submenu(_, subEnabled, children):
                    if let found = latest(id, in: children, enabled: enabled && subEnabled) { return found }
                default: break
                }
            }
            return nil
        }

        private func update(_ menu: NSMenu, from old: [TrainerPopupMenuEntry], to new: [TrainerPopupMenuEntry], enabled: Bool) {
            for (item, (old, new)) in zip(menu.items, zip(old, new)) where old != new {
                style(item, as: new, enabled: enabled)
                if case let (.submenu(_, _, before), .submenu(_, subEnabled, after)) = (old, new), let child = item.submenu {
                    update(child, from: before, to: after, enabled: enabled && subEnabled)
                }
            }
        }

        private func keep(_ menu: NSMenu, asIn entries: [TrainerPopupMenuEntry]) {
            for item in menu.items {
                if let child = item.submenu { keep(child, asIn: entries) }
                guard let id = item.representedObject as? String else { continue }
                if let latest = Self.latest(id, in: entries, enabled: enabled) {
                    style(item, as: latest.entry, enabled: latest.enabled)
                } else {
                    item.isEnabled = false
                }
            }
        }

        private func check(_ menu: NSMenu, _ entries: [TrainerPopupMenuEntry]) {
            for (item, entry) in zip(menu.items, entries) {
                switch entry {
                case let .item(_, _, _, selected, _):
                    let state: NSControl.StateValue = selected ? .on : .off
                    if item.state != state { item.state = state }
                case let .submenu(_, _, children):
                    if item.state != .off { item.state = .off }
                    if let child = item.submenu { check(child, children) }
                case .sectionHeader: break
                }
            }
        }

        private func populate(_ menu: NSMenu, with entries: [TrainerPopupMenuEntry], enabled: Bool) {
            for entry in entries {
                switch entry {
                case let .sectionHeader(header):
                    menu.addItem(.sectionHeader(title: header))
                case let .item(id, _, _, _, _):
                    let item = TrainerPopupDescriptionItem(title: "", action: #selector(Coordinator.selectItem(_:)), keyEquivalent: "")
                    item.target = self
                    item.representedObject = id
                    currentItems.insert(ObjectIdentifier(item))
                    style(item, as: entry, enabled: enabled)
                    menu.addItem(item)
                case let .submenu(_, subEnabled, subEntries):
                    let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
                    let child = NSMenu()
                    child.delegate = descriptionHover
                    child.autoenablesItems = false
                    populate(child, with: subEntries, enabled: enabled && subEnabled)
                    item.submenu = child
                    style(item, as: entry, enabled: enabled)
                    menu.addItem(item)
                }
            }
        }

        private func style(_ item: NSMenuItem, as entry: TrainerPopupMenuEntry, enabled: Bool) {
            func label(_ label: TrainerPopupLabel, enabled: Bool) {
                item.isEnabled = enabled
                item.title = label.plainText
                item.attributedTitle = label.attributed(
                    item.title, font: NSFont.menuFont(ofSize: 0), primaryColor: nil,
                    mutedColor: enabled ? .secondaryLabelColor : .tertiaryLabelColor
                )
            }
            switch entry {
            case let .sectionHeader(header):
                item.title = header
            case let .item(_, text, itemEnabled, _, toolTip):
                label(text, enabled: enabled && itemEnabled)
                (item as? TrainerPopupDescriptionItem)?.descriptionText = toolTip
                item.toolTip = item.isEnabled ? nil : toolTip
            case let .submenu(text, subEnabled, _):
                label(text, enabled: enabled && subEnabled)
                item.submenu?.title = item.title
            }
        }
    }

    package func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    package func makeNSView(context: Context) -> NSPopUpButton {
        let button = TrainerPopupDescriptionButton(frame: .zero, pullsDown: false)
        // Only controls created here as unavailable may share the first
        // measurement. The native cell verifies the final styling.
        button.canShareInitialPlaceholder = !enabled
        button.descriptionHover = context.coordinator.descriptionHover
        context.coordinator.button = button
        button.controlSize = .regular
        button.font = .systemFont(ofSize: NSFont.systemFontSize)
        button.alignment = .left
        button.lineBreakMode = .byTruncatingTail
        button.autoenablesItems = false
        button.menu?.autoenablesItems = false
        button.menu?.delegate = context.coordinator.descriptionHover
        if let cell = button.cell as? NSPopUpButtonCell {
            cell.usesItemFromMenu = false
        }
        button.setContentHuggingPriority(.defaultLow, for: .horizontal)
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return button
    }

    package func updateNSView(_ button: NSPopUpButton, context: Context) {
        let coordinator = context.coordinator
        if coordinator.parent.selectionIdentity != selectionIdentity || coordinator.enabled != enabled { coordinator.retire() }
        coordinator.parent = self
        coordinator.enabled = enabled
        coordinator.descriptionHover.pageVisibility = context.environment.trainerGamePageVisibility
        coordinator.descriptionHover.closedText = toolTip.flatMap { $0.isEmpty ? nil : $0 }
        if button.isEnabled != enabled { button.isEnabled = enabled }
        if button.menu?.title != menuTitle { button.menu?.title = menuTitle }
        let identifier = accessibilityIdentifier ?? menuTitle
        if button.identifier?.rawValue != identifier { button.identifier = NSUserInterfaceItemIdentifier(identifier) }
        if button.accessibilityIdentifier() != identifier { button.setAccessibilityIdentifier(identifier) }
        if let cell = button.cell as? NSPopUpButtonCell {
            if cell.isEnabled != enabled { cell.isEnabled = enabled }
            if cell.accessibilityIdentifier() != identifier { cell.setAccessibilityIdentifier(identifier) }
        }
        coordinator.applyTitle()
        // Not here: SwiftUI would add what the entries read to what this control follows.
        if coordinator.descriptionHover.isMenuOpen {
            DispatchQueue.main.async { coordinator.refreshOpenMenu() }
        }
    }

    package static func dismantleNSView(_ button: NSPopUpButton, coordinator: Coordinator) {
        coordinator.retire()
        coordinator.button = nil
    }

    package func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSPopUpButton, context: Context) -> CGSize? {
        let size = (nsView as? TrainerPopupDescriptionButton)?.layoutSize ?? nsView.intrinsicContentSize
        let width = proposal.width.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? size.width
        return CGSize(width: width, height: size.height)
    }
}
