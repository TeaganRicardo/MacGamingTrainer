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
final class TrainerPopupDescriptionButton: NSPopUpButton {
    weak var descriptionHover: TrainerPopupDescriptionHover?
    private var descriptionTracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let descriptionTracking { removeTrackingArea(descriptionTracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        descriptionTracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        descriptionHover?.closedPointer(inside: true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        descriptionHover?.closedPointer(inside: false)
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
    var closedText: String? {
        didSet {
            if closedText != oldValue {
                panel?.orderOut(nil)
                dwell = TrainerPopupDescriptionDwell()
                presented = nil
                if closedHovered && closedText != nil { startTracking() }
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
            guard let item = menu.accessibilityHitTest(point) as? NSMenuItem, item.menu === menu,
                  let text = item.accessibilityHelp(), !text.isEmpty else { return nil }
            return Target(key: ObjectIdentifier(item), text: text, frame: item.accessibilityFrame(),
                          anchor: frame, opened: true)
        }
        guard trackedMenus.isEmpty, closedHovered, let button, let window = button.window,
              let closedText, !closedText.isEmpty else { return nil }
        let frame = window.convertToScreen(button.convert(button.bounds, to: nil))
        guard frame.contains(point) else { return nil }
        return Target(key: ObjectIdentifier(button), text: closedText, frame: frame,
                      anchor: frame, opened: false)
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
        guard NSApp.isActive, button?.window?.isVisible == true else {
            closedHovered = false
            hide()
            stopTrackingIfIdle()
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
        let pad: CGFloat = 8
        let maxWidth = max(100, min(420, visible.width - 4 * pad))
        let font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        let textSize = NSAttributedString(string: target.text, attributes: [.font: font])
            .boundingRect(with: NSSize(width: maxWidth - 2 * pad, height: .greatestFiniteMagnitude),
                          options: [.usesLineFragmentOrigin, .usesFontLeading]).size
        let width = min(maxWidth, ceil(textSize.width) + 2 * pad + 4)
        let height = min(visible.height - 2 * pad, ceil(textSize.height) + 2 * pad)
        let toRight = target.anchor.maxX + 6
        let toLeft = target.anchor.minX - width - 6
        let x = target.opened ? (toRight + width <= visible.maxX ? toRight : toLeft) : target.anchor.minX
        let y = target.opened ? target.frame.midY - height / 2 : target.anchor.minY - height - 5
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
        let label = NSTextField(wrappingLabelWithString: target.text)
        label.font = font
        label.textColor = .labelColor
        label.frame = background.bounds.insetBy(dx: pad, dy: pad)
        background.addSubview(label)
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
