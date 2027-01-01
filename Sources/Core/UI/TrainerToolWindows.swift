import AppKit
import SwiftUI

package enum TrainerToolCloseReason {
    case window, application
}

struct TrainerToolCloseStamp: Equatable {
    let window: UUID
    let revision: UInt64
    let ready: Bool
}

typealias TrainerToolCloseApprovals = [String: TrainerToolCloseStamp]

/// A tool supplies its own content and close policy. The Host owns the native
/// window; modules keep document/session meaning inside their content owner.
package struct TrainerToolWindowContent {
    let view: AnyView
    let canClose: () -> Bool
    /// Unlike the readiness probe, a native close request may ask the user.
    let approveClose: (TrainerToolCloseReason, @escaping (Bool) -> Void) -> Bool
    let closeRevision: () -> UInt64
    let onClose: () -> Void

    package init<Content: View>(canClose: @escaping () -> Bool = { true },
                        approveClose: @escaping (TrainerToolCloseReason, @escaping (Bool) -> Void) -> Bool = { _, _ in true },
                        closeRevision: @escaping () -> UInt64 = { 0 },
                        onClose: @escaping () -> Void = {},
                        @ViewBuilder content: () -> Content) {
        view = AnyView(content())
        self.canClose = canClose
        self.approveClose = approveClose
        self.closeRevision = closeRevision
        self.onClose = onClose
    }
}

package struct TrainerToolWindowActions {
    struct SaveManagement {
        let canOpen: () -> Bool
        let open: (String?) -> Void
    }

    package let open: (String, String, () -> TrainerToolWindowContent) -> Void
    var saveManagement: SaveManagement? = nil
    static let none = TrainerToolWindowActions(open: { _, _, _ in })
}

private struct TrainerToolWindowActionsKey: EnvironmentKey {
    static let defaultValue = TrainerToolWindowActions.none
}

private struct TrainerCloseToolWindowKey: EnvironmentKey {
    static let defaultValue: (() -> Void)? = nil
}

extension EnvironmentValues {
    package var trainerToolWindows: TrainerToolWindowActions {
        get { self[TrainerToolWindowActionsKey.self] }
        set { self[TrainerToolWindowActionsKey.self] = newValue }
    }

    package var trainerCloseToolWindow: (() -> Void)? {
        get { self[TrainerCloseToolWindowKey.self] }
        set { self[TrainerCloseToolWindowKey.self] = newValue }
    }
}

private struct TrainerToolWindowRoot: View {
    @ObservedObject var store: TrainerToolWindowStore
    let content: AnyView

    var body: some View { content.disabled(!store.interactionEnabled) }
}

@MainActor
final class TrainerToolWindowStore: NSObject, ObservableObject, NSWindowDelegate {
    private struct Entry {
        let window: NSWindow
        let content: TrainerToolWindowContent
        let identity = UUID()

        var closeStamp: TrainerToolCloseStamp {
            .init(window: identity, revision: content.closeRevision(), ready: content.canClose())
        }
    }
    private var entries: [String: Entry] = [:] {
        didSet { if hasOpenWindows == entries.isEmpty { hasOpenWindows = !entries.isEmpty } }
    }
    @Published private(set) var interactionEnabled = true
    @Published private(set) var hasOpenWindows = false
    var makeSaveManagementAction: ((TrainerLocalizationStore, TrainerTheme) -> TrainerToolWindowActions.SaveManagement)?

    func setInteractionEnabled(_ enabled: Bool) {
        interactionEnabled = enabled
        if !enabled {
            for entry in entries.values { entry.window.makeFirstResponder(nil) }
        }
    }

    /// Whether `window` is one of these windows, or a sheet on one.
    func owns(_ window: NSWindow) -> Bool {
        sequence(first: window, next: \.sheetParent).contains { shown in entries.values.contains { $0.window === shown } }
    }

    var canCloseAll: Bool { entries.values.allSatisfy { $0.content.canClose() } }

    var closeStamps: TrainerToolCloseApprovals { entries.mapValues(\.closeStamp) }

    func approveApplicationClose(
        keeping previous: TrainerToolCloseApprovals,
        completion: @escaping (TrainerToolCloseApprovals?) -> Void
    ) {
        let ids = entries.keys.sorted()
        var approved: TrainerToolCloseApprovals = [:]
        func next(_ index: Int) {
            guard index < ids.count else { completion(approved); return }
            let id = ids[index]
            guard let entry = entries[id] else { next(index + 1); return }
            if previous[id] == entry.closeStamp {
                approved[id] = previous[id]
                next(index + 1)
                return
            }

            var awaitingDecision = true
            let immediate = entry.content.approveClose(.application) { accepted in
                awaitingDecision = false
                if accepted {
                    approved[id] = entry.closeStamp
                    next(index + 1)
                } else {
                    completion(nil)
                }
            }
            if immediate {
                approved[id] = entry.closeStamp
                next(index + 1)
            } else if awaitingDecision {
                if entry.window.isMiniaturized { entry.window.deminiaturize(nil) }
                entry.window.makeKeyAndOrderFront(nil)
            }
        }
        next(0)
    }

    /// Application exit has already collected every close decision.
    func closeAll() {
        for entry in Array(entries.values) { entry.window.close() }
    }

    func actions(localization: TrainerLocalizationStore, theme: TrainerTheme) -> TrainerToolWindowActions {
        TrainerToolWindowActions(open: { [weak self] id, title, content in
            self?.open(id: id, title: title, localization: localization, theme: theme, content: content)
        }, saveManagement: makeSaveManagementAction?(localization, theme))
    }

    /// Reuse the existing view/model before invoking the factory. Opening the
    /// same entry again must not re-read a document or replace its drafts.
    @discardableResult
    func open(id: String, title: String, localization: TrainerLocalizationStore, theme: TrainerTheme,
              content: () -> TrainerToolWindowContent) -> NSWindow {
        if let entry = entries[id] {
            entry.window.title = title
            if entry.window.isMiniaturized { entry.window.deminiaturize(nil) }
            entry.window.makeKeyAndOrderFront(nil)
            return entry.window
        }
        let content = content()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 700),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.title = title
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.backgroundColor = NSColor(theme.background)
        window.delegate = self
        let root = TrainerToolWindowRoot(store: self, content: content.view)
            .environmentObject(localization)
            .trainerTheme(theme)
            .environment(\.trainerToolWindows, actions(localization: localization, theme: theme))
            .environment(\.trainerCloseToolWindow, { [weak window] in window?.performClose(nil) })
        let controller = NSHostingController(rootView: root)
        controller.sizingOptions = [.minSize]
        window.contentViewController = controller
        window.setContentSize(controller.view.fittingSize)
        window.center()
        entries[id] = Entry(window: window, content: content)
        window.makeKeyAndOrderFront(nil)
        return window
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let content = entries.values.first(where: { $0.window === sender })?.content else { return true }
        return content.canClose() && content.approveClose(.window) { [weak sender] accepted in
            if accepted { sender?.close() }
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              let id = entries.first(where: { $0.value.window === window })?.key,
              let entry = entries.removeValue(forKey: id) else { return }
        entry.content.onClose()
    }
}
