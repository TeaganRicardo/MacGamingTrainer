import AppKit
import Combine

/// The module validates and persists a shortcut; Core owns capture feedback.
package enum TrainerShortcutAssignmentResult: Equatable {
    case applied
    case conflict(actionID: String)
    case rejected(messageKey: String)
}

enum TrainerShortcutCaptureIssue: Equatable {
    case unrecognized
    case conflict(chordText: String, actionID: String)
    case rejected(messageKey: String)

    func text(actionName: (String) -> String) -> TrainerTextToken {
        switch self {
        case .unrecognized: return .init(key: "host.hotkeys.unrecognized")
        case .conflict(let chord, let action): return .init(key: "host.hotkeys.conflict", arguments: [chord, actionName(action)])
        case .rejected(let key): return .init(key: key)
        }
    }
}

/// One key monitor per open capture.
@MainActor
final class TrainerShortcutCaptureController: ObservableObject {
    @Published private(set) var capturingActionID: String?
    @Published private(set) var issue: TrainerShortcutCaptureIssue?

    private var monitor: Any?
    private var lifecycleObservers: [NSObjectProtocol] = []
    private var visibilityObserver: AnyCancellable?
    private var registrationToken: UUID?
    private var whileCurrent: (() -> Bool)?
    private var onAssign: ((String, HotkeyChord) -> TrainerShortcutAssignmentResult)?
    private var generation = 0
    private var pending = false

    /// A badge follows only whether it is the active recording target.
    func recording(for actionID: String) -> AnyPublisher<Bool, Never> {
        $capturingActionID.map { $0 == actionID }.removeDuplicates().eraseToAnyPublisher()
    }

    func begin(
        actionID: String,
        in window: NSWindow? = nil,
        visibility: AnyPublisher<Bool, Never>? = nil,
        whileCurrent: @escaping () -> Bool = { true },
        onAssign: @escaping (String, HotkeyChord) -> TrainerShortcutAssignmentResult
    ) {
        cancel()
        issue = nil
        capturingActionID = actionID
        self.onAssign = onAssign
        self.whileCurrent = whileCurrent
        registrationToken = GlobalHotkeys.beginShortcutCapture()
        let inline = window != nil
        let center = NotificationCenter.default
        lifecycleObservers.append(center.addObserver(forName: NSApplication.didResignActiveNotification,
                                                      object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.cancel() }
        })
        if let window {
            lifecycleObservers.append(center.addObserver(forName: NSWindow.didResignKeyNotification,
                                                          object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.cancel() }
            })
        }
        let events: NSEvent.EventTypeMask = inline ? [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown] : .keyDown
        monitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self, weak window] event in
            guard let self else { return event }
            // The inline recorder owns the clicked badge, not the rest of
            // the window. A different click or window keeps its own input.
            if inline && (event.type != .keyDown || window == nil || event.window !== window) {
                self.cancelAfterEvent()
                return event
            }
            // nil means the handler consumed the key. Optional-coalescing here
            // would accidentally forward captured input to native controls.
            return self.handleKeyDown(event)
        }
        if monitor == nil {
            cancel()
            issue = .rejected(messageKey: "host.hotkeys.captureUnavailable")
        } else {
            // A page can hide and return before a queued key assignment.
            // Retire the recording at the actual owner transition.
            visibilityObserver = visibility?.sink { [weak self] visible in
                if !visible { self?.cancel() }
            }
        }
    }

    /// Returns nil for consumed events. Late queued assignments must never
    /// commit after Escape, sheet dismissal, page selection or a new capture.
    @discardableResult
    func handleKeyDown(_ event: NSEvent) -> NSEvent? {
        guard let actionID = capturingActionID else { return event }
        guard !pending else { return nil }
        let capturedGeneration = generation

        if event.keyCode == 53 {
            cancelAfterEvent()
            return nil
        }
        guard let chord = HotkeyChord.capture(event) else {
            issue = .unrecognized
            return nil
        }
        pending = true
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == capturedGeneration,
                  self.capturingActionID == actionID else { return }
            guard self.whileCurrent?() != false else { self.cancel(); return }
            // Apply while global bindings remain suspended. The module's
            // registration update is deferred until the capture releases them.
            let outcome = self.onAssign?(actionID, chord)
            self.finishCapture()
            switch outcome {
            case .applied:
                self.issue = nil
            case .conflict(let conflictID):
                self.issue = .conflict(chordText: chord.displayText, actionID: conflictID)
            case .rejected(let key):
                self.issue = .rejected(messageKey: key)
            case nil:
                self.issue = .unrecognized
            }
        }
        return nil
    }

    private func cancelAfterEvent() {
        // Stop accepting input now, but remove the native monitor only after
        // it has returned to AppKit. Another click may start a new recording.
        generation &+= 1
        capturingActionID = nil
        pending = true
        let capturedGeneration = generation
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == capturedGeneration else { return }
            self.cancel()
        }
    }

    func cancel() {
        finishCapture()
        issue = nil
    }

    private func finishCapture() {
        generation &+= 1
        pending = false
        capturingActionID = nil
        onAssign = nil
        whileCurrent = nil
        visibilityObserver = nil
        lifecycleObservers.forEach(NotificationCenter.default.removeObserver)
        lifecycleObservers.removeAll()
        if let monitor {
            self.monitor = nil
            NSEvent.removeMonitor(monitor)
        }
        if let token = registrationToken {
            registrationToken = nil
            GlobalHotkeys.endShortcutCapture(token)
        }
    }

    isolated deinit {
        lifecycleObservers.forEach(NotificationCenter.default.removeObserver)
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let registrationToken { GlobalHotkeys.endShortcutCapture(registrationToken) }
    }
}
