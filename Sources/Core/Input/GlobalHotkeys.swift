import Foundation
import AppKit
import Carbon

extension HotkeyChord {
    static func capture(_ event: NSEvent) -> HotkeyChord? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var modifiers: UInt32 = 0
        if flags.contains(.control) { modifiers |= controlModifier }
        if flags.contains(.option) { modifiers |= optionModifier }
        if flags.contains(.shift) { modifiers |= shiftModifier }
        if flags.contains(.command) { modifiers |= commandModifier }
        guard let label = label(for: event), !label.isEmpty else { return nil }
        return HotkeyChord(keyCode: UInt32(event.keyCode), modifiers: modifiers, keyLabel: label)
    }

    private static func label(for event: NSEvent) -> String? {
        if let label = specialLabels[UInt32(event.keyCode)] { return label }
        func printable(_ raw: String?) -> String? {
            guard let raw else { return nil }
            let visible = raw.uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !visible.isEmpty, visible.unicodeScalars.allSatisfy({
                $0.properties.generalCategory != .control && !(0xF700...0xF7FF).contains($0.value)
            }) else { return nil }
            return String(visible.prefix(8))
        }
        if let text = printable(event.charactersIgnoringModifiers) { return text }
        // Dead keys and keypad events can have an empty text payload. Ask
        // the active layout for the physical key without a modifier layer.
        guard event.keyCode < 128 else { return nil }
        return printable(event.characters(byApplyingModifiers: []))
    }
}

/// A repeatable registered shortcut advances only after a successful receipt.
/// The owner becomes nil when the action is no longer eligible to repeat.
package struct TrainerHeldHotkey {
    let owner: @MainActor () -> UInt64?
    let ready: @MainActor () -> Bool
    let step: @MainActor (@escaping (Bool) -> Void) -> Void

    package init(owner: @escaping @MainActor () -> UInt64?,
                 ready: @escaping @MainActor () -> Bool = { true },
                 step: @escaping @MainActor (@escaping (Bool) -> Void) -> Void) {
        self.owner = owner
        self.ready = ready
        self.step = step
    }
}

package struct HotkeyBinding {
    /// Snapshot the owner on key-down and check it before each delivery.
    package typealias OwnerCheck = @MainActor () -> Bool

    let actionID: String
    let chord: HotkeyChord
    let hold: TrainerHeldHotkey?
    let captureOwner: @MainActor () -> OwnerCheck

    package init(actionID: String, chord: HotkeyChord, hold: TrainerHeldHotkey? = nil,
                 captureOwner: @escaping @MainActor () -> OwnerCheck = { { true } }) {
        self.actionID = actionID
        self.chord = chord
        self.hold = hold
        self.captureOwner = captureOwner
    }
}

package struct TrainerHotkeyRegistrationConflict: Equatable {
    let actionID: String
    let chordText: String
    let status: Int32
}

package enum TrainerHotkeyRegistrationFailure: Equatable {
    case listenerInitialization(status: Int32)
    case registrationConflicts([TrainerHotkeyRegistrationConflict])

    /// The shortcut sheet names the controls and the system's codes.
    var currentIssue: TrainerTextToken {
        switch self {
        case .listenerInitialization(let status):
            TrainerTextToken(key: "host.hotkeys.listenerFailed", arguments: [String(status)])
        case .registrationConflicts(let conflicts):
            TrainerTextToken(key: "host.hotkeys.refusedKeys", arguments: [conflicts.map(\.chordText).joined(separator: ", ")])
        }
    }
}

/// Receives only Carbon edges for this application's registered hotkey IDs.
/// Registration and event delivery are separate so the native fixture can
/// exercise this handler using its own app target without reserving any keys.
@MainActor
final class TrainerHotkeyDelivery {
    typealias Timing = (delay: Duration, interval: Duration)

    private struct Binding {
        let registration = UUID()
        let hotkey: HotkeyBinding
        let action: @MainActor () -> Void
        var holdEpoch: UInt64 = 0
    }

    @MainActor
    private final class Press {
        var waiting = false
        var accepted = true
        var task: Task<Void, Never>?
    }

    private let signature: OSType
    private let timing: @MainActor () -> Timing?
    private var handler: EventHandlerRef?
    private(set) var installStatus: OSStatus = noErr
    private var bindings: [UInt32: Binding] = [:]
    private var presses: [UInt32: Press] = [:]

    init(target: EventTargetRef?, signature: OSType, timing: @escaping @MainActor () -> Timing?) {
        self.signature = signature
        self.timing = timing
        var types = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        installStatus = InstallEventHandler(target, { _, event, context -> OSStatus in
            guard let context, let event else { return OSStatus(eventNotHandledErr) }
            var identity = EventHotKeyID()
            let result = GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                nil, MemoryLayout<EventHotKeyID>.size, nil, &identity
            )
            guard result == noErr else { return result }
            let kind = GetEventKind(event)
            let id = identity.id
            // Carbon delivers application-target hotkeys on the main event loop.
            return MainActor.assumeIsolated {
                let delivery = Unmanaged<TrainerHotkeyDelivery>.fromOpaque(context).takeUnretainedValue()
                guard identity.signature == delivery.signature, let binding = delivery.bindings[id] else {
                    return OSStatus(eventNotHandledErr)
                }
                if binding.hotkey.hold == nil {
                    guard kind == UInt32(kEventHotKeyPressed) else { return OSStatus(eventNotHandledErr) }
                    let registration = binding.registration
                    let stillCurrent = binding.hotkey.captureOwner()
                    DispatchQueue.main.async { [weak delivery] in
                        guard let current = delivery?.bindings[id], current.registration == registration, stillCurrent() else { return }
                        current.action()
                    }
                } else if kind == UInt32(kEventHotKeyPressed) {
                    delivery.press(id)
                } else {
                    delivery.release(id)
                }
                return noErr
            }
        }, types.count, &types, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    static func systemTiming() -> Timing? {
        let delay = NSEvent.keyRepeatDelay, interval = NSEvent.keyRepeatInterval
        guard delay.isFinite, interval.isFinite, delay > 0, interval > 0 else { return nil }
        return (.seconds(delay), .seconds(interval))
    }

    func add(_ id: UInt32, _ hotkey: HotkeyBinding, action: @escaping @MainActor () -> Void) {
        bindings[id] = Binding(hotkey: hotkey, action: action)
    }

    func remove(_ id: UInt32) {
        release(id)
        bindings.removeValue(forKey: id)
    }

    /// Hard admission loss retires both queued taps and a running repeat.
    /// Keep the press until key-up so duplicate down edges cannot rearm it.
    func invalidateHold(_ id: UInt32) {
        guard bindings[id]?.hotkey.hold != nil else { return }
        bindings[id]?.holdEpoch &+= 1
        presses[id]?.task?.cancel()
    }

    private func press(_ id: UInt32) {
        guard presses[id] == nil, let binding = bindings[id], let hold = binding.hotkey.hold else { return }
        let registration = binding.registration
        let holdEpoch = binding.holdEpoch
        let stillCurrent = binding.hotkey.captureOwner()
        let press = Press()
        presses[id] = press
        let generation = hold.owner()
        DispatchQueue.main.async { [weak self, press] in
            // Even a quick down/up is one tap. If the binding/owner changed
            // before dispatch, do not hand that old press to its replacement.
            guard let self, self.bindings[id]?.registration == registration,
                  self.bindings[id]?.holdEpoch == holdEpoch, stillCurrent(), hold.owner() == generation else { return }
            self.send(hold, for: press)
            guard self.presses[id] === press, let generation,
                  let timing = self.timing(), press.accepted,
                  self.bindings[id]?.holdEpoch == holdEpoch else { return }
            press.task = Task { @MainActor [weak self, weak press] in
                do {
                    try await Task.sleep(for: timing.delay)
                    while let press, !Task.isCancelled, press.accepted, stillCurrent(), hold.owner() == generation {
                        if !press.waiting && hold.ready() { self?.send(hold, for: press) }
                        try await Task.sleep(for: timing.interval)
                    }
                } catch {
                    // Key-up, rebound shortcut or page switch cancels the timer.
                }
            }
        }
    }

    private func send(_ hold: TrainerHeldHotkey, for press: Press) {
        press.waiting = true
        hold.step { [weak press] accepted in
            press?.waiting = false
            press?.accepted = accepted
        }
    }

    private func release(_ id: UInt32) {
        presses.removeValue(forKey: id)?.task?.cancel()
    }

    isolated deinit {
        for press in presses.values { press.task?.cancel() }
        if let handler { RemoveEventHandler(handler) }
    }
}

@MainActor
private final class TrainerGlobalHotkeyRegistry {
    static let shared = TrainerGlobalHotkeyRegistry()
    private static let signature: OSType = 0x4D475452
    private let delivery = TrainerHotkeyDelivery(target: GetApplicationEventTarget(),
                                                 signature: TrainerGlobalHotkeyRegistry.signature,
                                                 timing: TrainerHotkeyDelivery.systemTiming)
    var handlerInstallStatus: OSStatus { delivery.installStatus }
    private var nextEventID: UInt32 = 0
    private var references: [UInt32: EventHotKeyRef] = [:]
    private(set) var selectedGameID: String?
    private var owners: [UUID: WeakOwner] = [:]
    private var activeCaptureTokens: Set<UUID> = []

    var isCapturingShortcut: Bool { !activeCaptureTokens.isEmpty }

    private final class WeakOwner {
        weak var value: GlobalHotkeys?
        init(_ value: GlobalHotkeys) { self.value = value }
    }

    func add(_ owner: GlobalHotkeys, id: UUID) { owners[id] = WeakOwner(owner) }
    func remove(id: UUID) { owners.removeValue(forKey: id) }

    /// Temporarily release Carbon registrations so a captured chord reaches
    /// the local NSEvent monitor. A token protects nested/reopened sheets.
    func beginShortcutCapture() -> UUID {
        let token = UUID()
        if activeCaptureTokens.isEmpty {
            for owner in owners.values.compactMap(\.value) { owner.unregister() }
        }
        activeCaptureTokens.insert(token)
        return token
    }

    func endShortcutCapture(_ token: UUID) {
        guard activeCaptureTokens.remove(token) != nil, activeCaptureTokens.isEmpty else { return }
        for owner in owners.values.compactMap(\.value) { owner.updateRegistration() }
    }

    func selectGame(_ id: String?) {
        guard selectedGameID != id else { return }
        selectedGameID = id
        let current = owners.values.compactMap(\.value)
        for owner in current { owner.unregister() }
        for owner in current { owner.updateRegistration() }
    }

    /// A stopped game's model can outlive it in a closing view. Its shortcuts must
    /// not compete with those of the game's next version, which has the same ID.
    func retire(gameID: String) {
        for owner in owners.values.compactMap(\.value) where owner.gameID == gameID { owner.retire() }
    }

    func register(_ binding: HotkeyBinding, action: @escaping @MainActor () -> Void) -> (UInt32?, OSStatus) {
        nextEventID += 1
        let id = nextEventID
        var reference: EventHotKeyRef?
        let chord = binding.chord
        let status = RegisterEventHotKey(
            chord.keyCode, chord.modifiers, EventHotKeyID(signature: Self.signature, id: id),
            GetApplicationEventTarget(), 0, &reference
        )
        guard status == noErr, let reference else { return (nil, status) }
        references[id] = reference
        delivery.add(id, binding, action: action)
        return (id, noErr)
    }

    func invalidateHolds(_ ids: [UInt32]) {
        for id in ids { delivery.invalidateHold(id) }
    }

    func unregister(_ ids: [UInt32]) {
        for id in ids {
            if let reference = references.removeValue(forKey: id) { UnregisterEventHotKey(reference) }
            delivery.remove(id)
        }
    }
}

@MainActor
package final class GlobalHotkeys {
    private let registry = TrainerGlobalHotkeyRegistry.shared
    private let ownerID = UUID()
    fileprivate let gameID: String
    private var retired = false
    private var registeredIDs: [UInt32] = []
    private var bindings: [HotkeyBinding] = []
    private let registrationChanged: @MainActor (TrainerHotkeyRegistrationFailure?) -> Void
    let action: @MainActor (String) -> Void

    static func selectGame(_ id: String?) { TrainerGlobalHotkeyRegistry.shared.selectGame(id) }
    static func retire(gameID: String) { TrainerGlobalHotkeyRegistry.shared.retire(gameID: gameID) }
    static var isCapturingShortcut: Bool { TrainerGlobalHotkeyRegistry.shared.isCapturingShortcut }
    static func beginShortcutCapture() -> UUID { TrainerGlobalHotkeyRegistry.shared.beginShortcutCapture() }
    static func endShortcutCapture(_ token: UUID) { TrainerGlobalHotkeyRegistry.shared.endShortcutCapture(token) }

    init(gameID: String,
         registrationChanged: @escaping @MainActor (TrainerHotkeyRegistrationFailure?) -> Void = { _ in },
         action: @escaping @MainActor (String) -> Void) {
        self.gameID = gameID
        self.registrationChanged = registrationChanged
        self.action = action
        registry.add(self, id: ownerID)
    }

    @discardableResult
    package func register(_ bindings: [HotkeyBinding]) -> TrainerHotkeyRegistrationFailure? {
        self.bindings = bindings
        return updateRegistration()
    }

    /// Use for a hard availability transition, not ordinary transport busy.
    package func invalidateHeldPresses() {
        registry.invalidateHolds(registeredIDs)
    }

    fileprivate func unregister() {
        registry.unregister(registeredIDs)
        registeredIDs.removeAll()
    }

    fileprivate func retire() {
        retired = true
        unregister()
    }

    @discardableResult
    fileprivate func updateRegistration() -> TrainerHotkeyRegistrationFailure? {
        unregister()
        guard !retired, registry.selectedGameID == gameID, !registry.isCapturingShortcut else { return nil }
        guard registry.handlerInstallStatus == noErr else {
            let failure = TrainerHotkeyRegistrationFailure.listenerInitialization(status: registry.handlerInstallStatus)
            registrationChanged(failure)
            return failure
        }
        var failures: [TrainerHotkeyRegistrationConflict] = []
        let perform = action
        let scope = gameID
        for binding in bindings {
            let (id, status) = registry.register(binding) { [weak registry] in
                guard registry?.selectedGameID == scope, registry?.isCapturingShortcut == false else { return }
                perform(binding.actionID)
            }
            if let id {
                registeredIDs.append(id)
            } else {
                failures.append(TrainerHotkeyRegistrationConflict(
                    actionID: binding.actionID, chordText: binding.chord.displayText, status: status
                ))
            }
        }
        let failure: TrainerHotkeyRegistrationFailure? = failures.isEmpty ? nil : .registrationConflicts(failures)
        registrationChanged(failure)
        return failure
    }

    isolated deinit {
        registry.unregister(registeredIDs)
        registry.remove(id: ownerID)
    }
}
