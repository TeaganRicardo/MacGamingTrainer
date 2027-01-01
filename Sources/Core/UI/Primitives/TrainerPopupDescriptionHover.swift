import AppKit
import Combine

/// Only one pending dwell is tracked, regardless of menu size. Selection,
/// keyboard navigation and hit-testing stay owned by AppKit.
enum TrainerPopupDescriptionDwell {
    static let delay: TimeInterval = 0.200
    static let duration: Duration = .milliseconds(200)
}

@MainActor
package final class TrainerPopupDescriptionButton: NSPopUpButton {
    package var descriptionText: String? { descriptionHover?.closedText }
    weak var descriptionHover: TrainerPopupDescriptionHover?
    private var descriptionTracking: NSTrackingArea?
    private var measuredSize: NSSize?
    var canShareInitialPlaceholder = false

    private static let standardFont = NSFont.systemFont(ofSize: NSFont.systemFontSize)
    private static let standardDash = NSAttributedString(string: "—", attributes: [
        .font: standardFont, .foregroundColor: NSColor.disabledControlTextColor
    ])

    private struct Placeholder {
        let appearance: NSAppearance.Name
        let direction: NSUserInterfaceLayoutDirection
        let size: NSSize
    }
    private static var placeholder: Placeholder?

    // Row layout proposes multiple widths for the same closed title.
    // AppKit invalidates its natural size when the cell or font changes.
    var layoutSize: NSSize {
        if let measuredSize { return measuredSize }
        let size = canShareInitialPlaceholder ? initialSize() : intrinsicContentSize
        canShareInitialPlaceholder = false
        measuredSize = size
        return size
    }

    // A page first creates many identical disabled, empty popups. Ask AppKit
    // once for their shared dash before attachment. Every later invalidation
    // and every attached control still measures its own native cell.
    private func initialSize() -> NSSize {
        guard window == nil, !isEnabled, numberOfItems == 0, controlSize == .regular, font == Self.standardFont,
              isBordered, bezelStyle == .rounded, !pullsDown, image == nil,
              let cell = cell as? NSPopUpButtonCell, !cell.usesItemFromMenu, cell.arrowPosition == .arrowAtBottom,
              let item = cell.menuItem, !item.isEnabled, item.image == nil,
              item.attributedTitle?.isEqual(to: Self.standardDash) == true else {
            return intrinsicContentSize
        }
        if let cached = Self.placeholder, cached.appearance == effectiveAppearance.name,
           cached.direction == userInterfaceLayoutDirection {
            return cached.size
        }
        let size = intrinsicContentSize
        if Self.placeholder == nil {
            DispatchQueue.main.async { Self.placeholder = nil }
        }
        Self.placeholder = Placeholder(appearance: effectiveAppearance.name,
                                       direction: userInterfaceLayoutDirection, size: size)
        return size
    }

    package override func invalidateIntrinsicContentSize() {
        measuredSize = nil
        super.invalidateIntrinsicContentSize()
    }

    package override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let descriptionTracking { removeTrackingArea(descriptionTracking) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        descriptionTracking = area
    }

    package override func viewDidHide() {
        super.viewDidHide()
        descriptionHover?.reset()
    }

    package override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            canShareInitialPlaceholder = false
            measuredSize = nil
        }
        descriptionHover?.ownerWindowChanged()
    }

    package override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        descriptionHover?.closedPointerEntered()
    }

    package override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        descriptionHover?.closedPointerMoved()
    }

    package override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        descriptionHover?.closedPointerExited()
    }
}

package final class TrainerPopupDescriptionItem: NSMenuItem {
    package var descriptionText: String?
}

/// The same TextKit container measures and paints the tooltip. Trimming outer
/// whitespace avoids a trailing line fragment without collapsing paragraphs.
@MainActor
enum TrainerPopupDescriptionText {
    private final class TextView: NSTextView {
        var retainedStorage: NSTextStorage?
    }

    static func make(_ raw: String, maxWidth: CGFloat, maxHeight: CGFloat) -> (view: NSTextView, size: NSSize)? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor]
        let naturalWidth = text.split(separator: "\n").map {
            (String($0) as NSString).size(withAttributes: attributes).width
        }.max() ?? 0
        let width = min(maxWidth, max(1, ceil(naturalWidth) + 1))
        let storage = NSTextStorage(string: text, attributes: attributes)
        let layout = NSLayoutManager()
        let container = NSTextContainer(containerSize: NSSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        let view = TextView(frame: .zero, textContainer: container)
        view.retainedStorage = storage
        view.isEditable = false
        view.isSelectable = false
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.isHorizontallyResizable = false
        view.isVerticallyResizable = false
        func contentHeight() -> CGFloat {
            layout.ensureLayout(for: container)
            return ceil(layout.usedRect(for: container).maxY)
        }
        var height = contentHeight()
        if height > maxHeight {
            var visibleEnd = 0
            layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: container)) { rect, _, _, range, stop in
                guard ceil(rect.maxY) <= maxHeight else { stop.pointee = true; return }
                visibleEnd = NSMaxRange(layout.characterRange(forGlyphRange: range, actualGlyphRange: nil))
            }
            guard visibleEnd > 0 else { return nil }
            // The complete description remains on the menu item.
            // Explicitly mark clipping even when it occurs between paragraphs.
            let utf16Prefix = (text as NSString).substring(to: visibleEnd)
            var visibleText = utf16Prefix.trimmingCharacters(in: .whitespacesAndNewlines)
            repeat {
                storage.setAttributedString(NSAttributedString(string: visibleText + "…", attributes: attributes))
                height = contentHeight()
                if height <= maxHeight { break }
                guard !visibleText.isEmpty else { return nil }
                visibleText.removeLast()
            } while true
        }
        return (view, NSSize(width: width, height: height))
    }
}

@MainActor
final class TrainerPopupDescriptionHover: NSObject, NSMenuDelegate {
    struct Target {
        let key: ObjectIdentifier
        let text: String
        let frame: NSRect
        let anchor: NSRect
        let opened: Bool
    }

    private enum Pending {
        case closed
        case menuItem(menu: NSMenu, item: TrainerPopupDescriptionItem)

        var key: ObjectIdentifier? {
            switch self {
            case .closed: return nil
            case let .menuItem(_, item): return ObjectIdentifier(item)
            }
        }

        var menu: NSMenu? {
            switch self {
            case .closed: return nil
            case let .menuItem(menu, _): return menu
            }
        }
    }

    private final class DescriptionPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    weak var button: NSPopUpButton?
    weak var pageVisibility: TrainerGamePageVisibility? {
        didSet {
            guard pageVisibility !== oldValue else { return }
            visibilityChange = pageVisibility?.$isVisible.sink { [weak self] visible in
                if !visible { self?.reset() }
            }
        }
    }
    private var viewportChange: AnyCancellable?
    private var visibilityChange: AnyCancellable?
    private var windowVisibilityChanges = Set<AnyCancellable>()

    var closedText: String? {
        didSet {
            // While the menu is open, the help belongs to an item.
            guard closedText != oldValue, trackedMenus.isEmpty else { return }
            cancelAndHide()
            if closedHovered, let closedText, !closedText.isEmpty { scheduleDwell(for: .closed) }
        }
    }
    private var closedHovered = false
    private var trackedMenus: [NSMenu] = []
    /// Whether the control's menu is open. A description can end earlier, for instance with the App's activation.
    private(set) var isMenuOpen = false
    var onRootMenuOpen: (() -> Void)?
    private var dwellTask: Task<Void, Never>?
    private var dwellGeneration: UInt64 = 0
    private var pending: Pending?
    private weak var presentedMenu: NSMenu?
    private var panel: DescriptionPanel?
    private var presented: ObjectIdentifier?
    private var shownFrame: NSRect = .zero
    private var shownText: String?
    private var resignActiveObserver: NSObjectProtocol?

    override init() {
        super.init()
        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reset() }
        }
    }

    isolated deinit {
        dwellTask?.cancel()
        if let resignActiveObserver {
            NotificationCenter.default.removeObserver(resignActiveObserver)
        }
        panel?.orderOut(nil)
    }

    func ownerWindowChanged() {
        reset()
        windowVisibilityChanges.removeAll()
        guard let window = button?.window else { return }
        // A floating description panel has its own native window. A hidden
        // owner may stop receiving mouse events without resigning the App.
        for name in [NSWindow.willCloseNotification, NSWindow.didMiniaturizeNotification] {
            NotificationCenter.default.publisher(for: name, object: window).sink { [weak self] _ in
                self?.reset()
            }.store(in: &windowVisibilityChanges)
        }
        NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification, object: window)
            .sink { [weak self, weak window] _ in
                if window?.isVisible != true { self?.reset() }
            }.store(in: &windowVisibilityChanges)
    }

    func closedPointerEntered() {
        closedPointerMoved()
    }

    func closedPointerMoved() {
        guard trackedMenus.isEmpty else { return }
        guard NSApp.isActive, ownerIsVisible, let button, let closedText, !closedText.isEmpty,
              let frame = visibleFrame, frame.contains(NSEvent.mouseLocation) else {
            closedHovered = false
            cancelAndHide()
            return
        }
        // A changed menu/selection can reset hover while the pointer remains
        // in the same tracking area. The next move can reclaim that area.
        closedHovered = true
        if presented == ObjectIdentifier(button) {
            if shownFrame != frame {
                show(Target(key: ObjectIdentifier(button), text: closedText, frame: frame, anchor: frame, opened: false))
            }
            return
        }
        if case .closed = pending, dwellTask != nil { return }
        scheduleDwell(for: .closed)
    }

    func closedPointerExited() {
        closedHovered = false
        guard trackedMenus.isEmpty else { return }
        cancelAndHide()
    }

    func menuWillOpen(_ menu: NSMenu) {
        if menu === button?.menu { isMenuOpen = true }
        closedHovered = false
        cancelAndHide()
        trackedMenus.removeAll { $0 === menu }
        trackedMenus.append(menu)
        if menu === button?.menu { onRootMenuOpen?() }
    }

    func menuDidClose(_ menu: NSMenu) {
        if menu === button?.menu { isMenuOpen = false }
        if let index = trackedMenus.firstIndex(where: { $0 === menu }) {
            trackedMenus.removeSubrange(index...)
        }
        cancelAndHide()
        if trackedMenus.isEmpty { closedPointerMoved() }
    }

    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        guard trackedMenus.contains(where: { $0 === menu }) else { return }
        guard NSApp.isActive, ownerIsVisible else {
            reset()
            return
        }
        guard let item = item as? TrainerPopupDescriptionItem, item.menu === menu,
              let text = item.descriptionText, !text.isEmpty else {
            if menu === pending?.menu || menu === presentedMenu || trackedMenus.last === menu {
                cancelAndHide()
            }
            return
        }
        let key = ObjectIdentifier(item)
        if presented == key {
            let itemFrame = item.accessibilityFrame()
            let menuFrame = menu.accessibilityFrame()
            if !itemFrame.isEmpty, !menuFrame.isEmpty, shownFrame != itemFrame || shownText != text {
                show(Target(key: key, text: text, frame: itemFrame, anchor: menuFrame, opened: true))
            }
            return
        }
        if pending?.key == key, dwellTask != nil { return }
        cancelAndHide()
        scheduleDwell(for: .menuItem(menu: menu, item: item))
    }

    /// The part of the closed control the player can see and point at.
    var visibleFrame: NSRect? {
        guard ownerIsVisible, let button, let window = button.window else { return nil }
        let visible = button.visibleRect.intersection(button.bounds)
        guard !visible.isEmpty else { return nil }
        return window.convertToScreen(button.convert(visible, to: nil))
    }

    private var ownerIsVisible: Bool {
        guard let button, button.window?.isVisible == true else { return false }
        return pageVisibility?.isVisible != false && !button.isHiddenOrHasHiddenAncestor
    }

    // Scrolling can move the button without a mouseExited event. The panel
    // floats independently, so invalidate even a partially scrolled anchor.
    private func observeClosedViewport() {
        guard viewportChange == nil, let scroll = button?.enclosingScrollView else { return }
        let center = NotificationCenter.default
        scroll.contentView.postsBoundsChangedNotifications = true
        viewportChange = center.publisher(for: NSScrollView.willStartLiveScrollNotification, object: scroll)
            .merge(with: center.publisher(for: NSView.boundsDidChangeNotification, object: scroll.contentView))
            .sink { [weak self] _ in self?.closedPointerExited() }
    }

    private func scheduleDwell(for target: Pending) {
        if case .closed = target { observeClosedViewport() }
        dwellTask?.cancel()
        dwellGeneration &+= 1
        let generation = dwellGeneration
        pending = target
        dwellTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: TrainerPopupDescriptionDwell.duration)
            } catch {
                return
            }
            guard let self, self.dwellGeneration == generation else { return }
            self.dwellTask = nil
            self.presentPending()
        }
    }

    private func presentPending() {
        guard let pending else { return }
        self.pending = nil
        guard NSApp.isActive, ownerIsVisible else {
            reset()
            return
        }
        switch pending {
        case .closed:
            guard trackedMenus.isEmpty, closedHovered, let button,
                  let closedText, !closedText.isEmpty,
                  let frame = visibleFrame, frame.contains(NSEvent.mouseLocation) else {
                hidePanel()
                return
            }
            let key = ObjectIdentifier(button)
            guard presented != key || shownFrame != frame else { return }
            presentedMenu = nil
            show(Target(key: key, text: closedText, frame: frame, anchor: frame, opened: false))
        case let .menuItem(menu, item):
            guard trackedMenus.contains(where: { $0 === menu }),
                  menu.highlightedItem === item, let text = item.descriptionText, !text.isEmpty else {
                hidePanel()
                return
            }
            let itemFrame = item.accessibilityFrame()
            let menuFrame = menu.accessibilityFrame()
            guard !itemFrame.isEmpty, !menuFrame.isEmpty else {
                hidePanel()
                return
            }
            let key = ObjectIdentifier(item)
            guard presented != key || shownFrame != itemFrame else { return }
            presentedMenu = menu
            show(Target(key: key, text: text, frame: itemFrame, anchor: menuFrame, opened: true))
        }
    }

    @discardableResult
    func show(_ target: Target) -> NSPanel? {
        let visible = NSScreen.screens.first { $0.frame.intersects(target.frame) }?.visibleFrame
            ?? NSScreen.main?.visibleFrame ?? .zero
        guard !visible.isEmpty else { return nil }
        let horizontalPad: CGFloat = 8
        let verticalPad: CGFloat = 6
        let gap: CGFloat = 6
        let left = max(0, target.anchor.minX - visible.minX - 2 * gap)
        let right = max(0, visible.maxX - target.anchor.maxX - 2 * gap)
        let above = max(0, visible.maxY - target.frame.maxY - 2 * gap)
        let below = max(0, target.frame.minY - visible.minY - 2 * gap)
        let beside = target.opened && max(left, right) >= 190
        let useRight = right >= min(420, left)
        let maxWidth = min(420, beside ? (useRight ? right : left) : visible.width - 4 * horizontalPad)
        let maxHeight = beside ? visible.height - 4 * verticalPad : max(below, above)
        guard maxWidth > 2 * horizontalPad, maxHeight > 2 * verticalPad,
              let text = TrainerPopupDescriptionText.make(target.text, maxWidth: maxWidth - 2 * horizontalPad,
                                                           maxHeight: maxHeight - 2 * verticalPad) else { return nil }
        let width = text.size.width + 2 * horizontalPad
        let height = text.size.height + 2 * verticalPad
        let useBelow = height <= below || height > above
        let x = beside ? (useRight ? target.anchor.maxX + gap : target.anchor.minX - width - gap) : target.frame.minX
        let y = beside ? target.frame.midY - height / 2
            : (useBelow ? target.frame.minY - height - gap : target.frame.maxY + gap)
        let bounds = NSRect(x: min(max(x, visible.minX + 2), visible.maxX - width - 2),
                            y: min(max(y, visible.minY + 2), visible.maxY - height - 2),
                            width: width, height: height)
        let panel = panel ?? DescriptionPanel(contentRect: bounds, styleMask: [.borderless, .nonactivatingPanel],
                                              backing: .buffered, defer: false)
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.helpWindow)))
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none

        let background = NSVisualEffectView(frame: NSRect(origin: .zero, size: bounds.size))
        background.material = .toolTip
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 6
        background.layer?.masksToBounds = true
        text.view.frame = background.bounds.insetBy(dx: horizontalPad, dy: verticalPad)
        background.addSubview(text.view)
        panel.contentView = background
        panel.setFrame(bounds, display: true)
        if !target.opened { observeClosedViewport() }
        panel.orderFrontRegardless()
        self.panel = panel
        presented = target.key
        shownFrame = target.frame
        shownText = target.text
        return panel
    }

    private func hidePanel() {
        viewportChange = nil
        panel?.orderOut(nil)
        presented = nil
        presentedMenu = nil
        shownFrame = .zero
        shownText = nil
    }

    private func cancelAndHide() {
        dwellGeneration &+= 1
        dwellTask?.cancel()
        dwellTask = nil
        pending = nil
        hidePanel()
    }

    /// The pointer can rest on an item while an open menu follows its readings. Help that is
    /// shown or due stays; only the highlighted item's own help can change it.
    func itemsChanged() {
        // AppKit can drop the highlight of an item that was disabled without a word.
        if let menu = pending?.menu ?? presentedMenu,
           menu.highlightedItem.map(ObjectIdentifier.init) != pending?.key ?? presented { cancelAndHide() }
        guard let menu = trackedMenus.last(where: { $0.highlightedItem != nil }) else { return }
        self.menu(menu, willHighlight: menu.highlightedItem)
    }

    func reset() {
        trackedMenus.removeAll()
        closedHovered = false
        cancelAndHide()
    }
}
