import AppKit

/// Only one pending dwell is tracked, regardless of menu size. Selection,
/// keyboard navigation and hit-testing stay owned by AppKit.
struct TrainerPopupDescriptionDwell {
    static let delay: TimeInterval = 0.200
    private var target: ObjectIdentifier?
    private var since: TimeInterval = 0

    mutating func isReady(for target: ObjectIdentifier?, at time: TimeInterval) -> Bool {
        if self.target != target {
            self.target = target
            since = time
        }
        return target != nil && time - since >= Self.delay
    }
}

@MainActor
package final class TrainerPopupDescriptionButton: NSPopUpButton {
    package var descriptionText: String? { descriptionHover?.closedText }
    weak var descriptionHover: TrainerPopupDescriptionHover?
    private var descriptionTracking: NSTrackingArea?

    package override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let descriptionTracking { removeTrackingArea(descriptionTracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        descriptionTracking = area
    }

    package override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        descriptionHover?.closedPointer(inside: true)
    }

    package override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        descriptionHover?.closedPointer(inside: false)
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
    private struct Target {
        let key: ObjectIdentifier
        let text: String
        let frame: NSRect
        let anchor: NSRect
        let opened: Bool
    }

    private final class DescriptionPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    weak var button: NSPopUpButton?
    weak var pageVisibility: TrainerGamePageVisibility?
    var closedText: String? {
        didSet {
            if closedText != oldValue {
                panel?.orderOut(nil)
                dwell = TrainerPopupDescriptionDwell()
                presented = nil
                if closedHovered && closedText != nil { startTracking() } else { stopTrackingIfIdle() }
            }
        }
    }
    private var closedHovered = false
    private var trackedMenus: [NSMenu] = []
    private var timer: Timer?
    private var dwell = TrainerPopupDescriptionDwell()
    private var panel: DescriptionPanel?
    private var presented: ObjectIdentifier?
    private var shownAnchor: NSRect = .zero

    func closedPointer(inside: Bool) {
        guard trackedMenus.isEmpty else { return }
        closedHovered = inside
        if inside && closedText != nil { startTracking() } else { stopTrackingIfIdle() }
    }

    func menuWillOpen(_ menu: NSMenu) {
        closedHovered = false
        hide()
        trackedMenus.removeAll { $0 === menu }
        trackedMenus.append(menu)
        startTracking()
    }

    func menuDidClose(_ menu: NSMenu) {
        if let index = trackedMenus.firstIndex(where: { $0 === menu }) {
            trackedMenus.removeSubrange(index...)
        }
        hide()
        stopTrackingIfIdle()
    }

    // A native menu hit-test includes disabled leaves, unlike highlightedItem.
    // Search active submenus first, without examining the underlying catalog.
    private func target(at point: NSPoint) -> Target? {
        for menu in trackedMenus.reversed() {
            let frame = menu.accessibilityFrame()
            guard frame.contains(point) else { continue }
            guard let item = menu.accessibilityHitTest(point) as? TrainerPopupDescriptionItem, item.menu === menu,
                  let text = item.descriptionText, !text.isEmpty else { return nil }
            return Target(key: ObjectIdentifier(item), text: text, frame: item.accessibilityFrame(),
                          anchor: frame, opened: true)
        }
        guard trackedMenus.isEmpty, closedHovered, let button,
              let closedText, !closedText.isEmpty,
              let frame = visibleFrame, frame.contains(point) else { return nil }
        return Target(key: ObjectIdentifier(button), text: closedText, frame: frame,
                      anchor: frame, opened: false)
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

    private func startTracking() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                self.update()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .eventTracking)
        self.timer = timer
        update()
    }

    private func update() {
        guard NSApp.isActive, ownerIsVisible else {
            reset()
            return
        }
        let target = target(at: NSEvent.mouseLocation)
        let ready = dwell.isReady(for: target?.key, at: ProcessInfo.processInfo.systemUptime)
        guard let target, ready else {
            panel?.orderOut(nil)
            presented = nil
            return
        }
        guard presented != target.key || shownAnchor != target.frame else { return }
        show(target)
    }

    private func show(_ target: Target) {
        let visible = NSScreen.screens.first { $0.frame.intersects(target.frame) }?.visibleFrame
            ?? NSScreen.main?.visibleFrame ?? .zero
        guard !visible.isEmpty else { return }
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
                                                           maxHeight: maxHeight - 2 * verticalPad) else { return }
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
        panel.orderFrontRegardless()
        self.panel = panel
        presented = target.key
        shownAnchor = target.frame
    }

    private func hide() {
        panel?.orderOut(nil)
        presented = nil
        dwell = TrainerPopupDescriptionDwell()
    }

    private func stopTrackingIfIdle() {
        if trackedMenus.isEmpty && (!closedHovered || closedText == nil) {
            timer?.invalidate()
            timer = nil
            hide()
        }
    }

    func reset() {
        trackedMenus.removeAll()
        closedHovered = false
        stopTrackingIfIdle()
    }
}
