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
        /// The entries that the menu's items were made for. Nil when the next opening has to make new ones.
        private var made: [TrainerPopupMenuEntry]?
        /// What each item shows. Empty once the items are retired.
        private var looks: [ObjectIdentifier: Look] = [:]
        private var reading = 0
        private var pendingRefresh: Int?
        private var lastTitle: TrainerPopupLabel?
        private var lastTitleFont: NSFont?
        private weak var titleItem: NSMenuItem?

        init(_ parent: TrainerNestedPopupButton) {
            self.parent = parent
            super.init()
            descriptionHover.onRootMenuOpen = { [weak self] in self?.settleOpenRefresh() }
        }

        @objc package func selectItem(_ sender: NSMenuItem) {
            // The menu can have been open for a while. Only what it would offer now can be picked.
            guard enabled, sender.isEnabled, looks[ObjectIdentifier(sender)] != nil,
                  let id = sender.representedObject as? String,
                  Self.looks(of: parent.entries())[Data(id.utf8)]?.item.enabled == true else { return }
            parent.onSelect(id)
        }

        /// AppKit places the menu by its selected item right after this. Its
        /// delegate is asked later, when the place is already decided.
        @objc private func menuWillPopUp(_ notification: Notification) {
            guard let button, let menu = button.menu else { return }
            let entries = read()
            if made.map({ Self.sameItems($0, entries) }) != true || menu.numberOfItems != entries.count {
                menu.removeAllItems()
                looks.removeAll()
                make(entries, in: menu)
            }
            made = entries
            // AppKit implicitly checks the first item when no top-level item is selected, and a click
            // checks the clicked one. It also unchecks the one before, but a shared value can mark several.
            let selection = entries.firstIndex { if case .item(_, _, _, true, _) = $0 { true } else { false } } ?? -1
            if button.indexOfSelectedItem != selection { button.selectItem(at: selection) }
            update(menu, to: entries, enabled: enabled)
            applyTitle()
        }

        /// An open menu keeps its items and their places, because the pointer is on one of them.
        fileprivate func refreshOpenMenu() {
            guard descriptionHover.isMenuOpen, !looks.isEmpty, let menu = button?.menu else { return }
            let entries = read()
            if let made, Self.sameItems(made, entries) {
                update(menu, to: entries, enabled: enabled)
            } else {
                // Other items can only be shown by the next opening. Until then these follow their IDs.
                made = nil
                follow(Self.looks(of: entries, enabled: enabled), in: menu)
            }
            descriptionHover.itemsChanged()
        }

        fileprivate func retire() {
            // A prepared menu may not be tracking yet. Retire its items visibly too.
            if let menu = button?.menu { follow([:], in: menu) }
            looks.removeAll()
            made = nil
            reading &+= 1
            pendingRefresh = nil
            descriptionHover.reset()
        }

        fileprivate func parentDidUpdate() {
            if descriptionHover.isMenuOpen {
                scheduleOpenRefresh()
            } else if made != nil {
                // The cached menu may have just been prepared. A parent snapshot can change
                // without an Observation notification. Mark it, but do not read while closed.
                // An ordinary next willPopUp reads afresh and supersedes this mark.
                pendingRefresh = reading
            }
        }

        /// Coalesce changes in one reading, including in AppKit's nested menu tracking loop.
        fileprivate func scheduleOpenRefresh(reading current: Int? = nil) {
            let current = current ?? reading
            guard reading == current, pendingRefresh != current else { return }
            pendingRefresh = current
            RunLoop.main.perform(inModes: [.default, .modalPanel, .eventTracking]) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.reading == current else { return }
                    self.settleOpenRefresh()
                }
            }
        }

        private func settleOpenRefresh() {
            // A change between willPopUp and menuWillOpen still belongs to this opening.
            guard pendingRefresh == reading, descriptionHover.isMenuOpen else { return }
            pendingRefresh = nil
            refreshOpenMenu()
        }

        /// The entries, and one more look if what they were made of changes while the menu is open.
        private func read() -> [TrainerPopupMenuEntry] {
            reading &+= 1
            pendingRefresh = nil
            let current = reading
            return withObservationTracking(parent.entries) { [weak self] in
                // Called before the change. Read only once that change has been applied.
                MainActor.assumeIsolated { self?.scheduleOpenRefresh(reading: current) }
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

        private struct Look: Equatable {
            let label: TrainerPopupLabel
            var enabled: Bool
            var selected = false
            var help: String?
        }

        /// By ID, each item and the submenu it is in. IDs are told apart by their bytes.
        private static func looks(of entries: [TrainerPopupMenuEntry], enabled: Bool = true,
                                  in submenu: Look? = nil) -> [Data: (item: Look, submenu: Look?)] {
            entries.reduce(into: [:]) { found, entry in
                switch entry {
                case .sectionHeader: break
                case let .item(id, label, itemEnabled, selected, help):
                    let item = Look(label: label, enabled: enabled && itemEnabled, selected: selected, help: help)
                    found.merge([Data(id.utf8): (item, submenu)]) { first, _ in first }
                case let .submenu(label, subEnabled, children):
                    let look = Look(label: label, enabled: enabled && subEnabled)
                    found.merge(looks(of: children, enabled: look.enabled, in: look)) { first, _ in first }
                }
            }
        }

        private func make(_ entries: [TrainerPopupMenuEntry], in menu: NSMenu) {
            for entry in entries {
                switch entry {
                case let .sectionHeader(header):
                    menu.addItem(.sectionHeader(title: header))
                case let .item(id, _, _, _, _):
                    let item = TrainerPopupDescriptionItem(title: "", action: #selector(Coordinator.selectItem(_:)), keyEquivalent: "")
                    item.target = self
                    item.representedObject = id
                    menu.addItem(item)
                case let .submenu(_, _, children):
                    let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
                    let child = NSMenu()
                    child.delegate = descriptionHover
                    child.autoenablesItems = false
                    make(children, in: child)
                    item.submenu = child
                    menu.addItem(item)
                }
            }
        }

        /// The items were made for entries like these, in the same places.
        private func update(_ menu: NSMenu, to entries: [TrainerPopupMenuEntry], enabled: Bool) {
            for (item, entry) in zip(menu.items, entries) {
                switch entry {
                case let .sectionHeader(header):
                    if item.title != header { item.title = header }
                case let .item(_, label, itemEnabled, selected, help):
                    show(.init(label: label, enabled: enabled && itemEnabled, selected: selected, help: help), on: item)
                case let .submenu(label, subEnabled, children):
                    show(.init(label: label, enabled: enabled && subEnabled), on: item)
                    if let child = item.submenu { update(child, to: children, enabled: enabled && subEnabled) }
                }
            }
        }

        /// An item that is gone keeps its words, disabled. It stays retired if its ID comes back: that one is
        /// another choice, for the next opening. A submenu has no ID: it is the one that its items are in now.
        private func follow(_ latest: [Data: (item: Look, submenu: Look?)], in menu: NSMenu) {
            func found(_ item: NSMenuItem) -> (item: Look, submenu: Look?)? {
                (item.representedObject as? String).flatMap { latest[Data($0.utf8)] }
            }
            for item in menu.items {
                let key = ObjectIdentifier(item)
                guard var look = looks[key] else { continue }
                var stays = false
                if let child = item.submenu {
                    follow(latest, in: child)
                    let left = child.items.filter { looks[ObjectIdentifier($0)] != nil }
                    stays = !left.isEmpty
                    look = left.lazy.compactMap { found($0)?.submenu }.first ?? look
                } else if let now = found(item) {
                    stays = true
                    look = now.item
                }
                if !stays {
                    look.enabled = false
                    look.selected = false
                }
                show(look, on: item)
                if !stays { looks[key] = nil }
            }
        }

        private func show(_ look: Look, on item: NSMenuItem) {
            // AppKit changes this one as well.
            let state: NSControl.StateValue = look.selected ? .on : .off
            if item.state != state { item.state = state }
            guard looks.updateValue(look, forKey: ObjectIdentifier(item)) != look else { return }
            item.isEnabled = look.enabled
            item.title = look.label.plainText
            item.attributedTitle = look.label.attributed(
                item.title, font: NSFont.menuFont(ofSize: 0), primaryColor: nil,
                mutedColor: look.enabled ? .secondaryLabelColor : .tertiaryLabelColor
            )
            item.submenu?.title = item.title
            if let item = item as? TrainerPopupDescriptionItem {
                item.descriptionText = look.help
                item.toolTip = look.enabled ? nil : look.help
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
        // Do not read here: SwiftUI would add what the entries read to what this control follows.
        coordinator.parentDidUpdate()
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
