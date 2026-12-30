import AppKit
import Carbon
import Foundation

@MainActor
enum HostHotkeyHoldJourney {
    private static func offlinePack() -> TrainerPackModel {
        let root = FileManager.default.temporaryDirectory
        let process = BackendProcess(executableURL: root.appendingPathComponent("missing-worker"))
        let services = TrainerModuleServices(
            descriptor: StubModule.descriptor,
            session: TrainerBackendSession(client: BackendClient(process: process)),
            logSink: TrainerLogSink(gameID: "stub", homeDirectory: root),
            targetObservation: TrainerTargetObservation(isRunning: false, launchGeneration: 0)
        )
        let declaration = #"""
        {"workbenchVersion":1,"session":{"refresh":{"command":"status"}},
         "sections":[{"id":"values","title":"stub.values","icon":"chart","groups":[{"kind":"rows","rows":[
           {"kind":"toggle","id":"enabled","title":"stub.enabled","icon":"shield","shortcut":true,
            "action":{"command":"set_enabled","valueParam":"value"}},
           {"kind":"action","id":"pick","title":"stub.pick","icon":"gift","button":"stub.add","shortcut":true,
            "inputs":[{"kind":"choice","id":"item","title":"stub.item","param":"item"}],"action":{"command":"apply"}}
         ]}]}]}
        """#
        return TrainerPackModel(workbench: try! JSONDecoder().decode(GamePackWorkbench.self, from: Data(declaration.utf8)),
                                commands: try! TrainerCommandAdmissionTable(packCommands: []),
                                services: services, defaults: InMemoryDefaults())
    }

    private final class Peer {
        var observed = 100
        var generation: UInt64 = 1
        var enabled = true
        var occupied = false
        var writes: [Int] = []
        var pending: ((Bool) -> Void)?

        func receive(_ step: Int, receipt: @escaping (Bool) -> Void) {
            precondition(pending == nil && !occupied, "a held speed step ran before its receipt or while transport was occupied")
            writes.append(observed + step)
            pending = receipt
        }

        func acknowledge(_ accepted: Bool = true) {
            guard let receipt = pending else { fatalError("test has no receipt to release") }
            pending = nil
            if accepted { observed = writes.last! }
            receipt(accepted)
        }
    }

    static func run() {
        let target = GetApplicationEventTarget()
        let signature: OSType = 0x4D475448
        let adapter = TrainerHotkeyDelivery(target: target, signature: signature) {
            (.milliseconds(20), .milliseconds(15))
        }
        precondition(adapter.installStatus == noErr, "test could not install app-target Carbon handler")
        let model = offlinePack()
        let shortcut = model.shortcutBinding(model.shortcuts.entries[0])
        let peer = Peer()
        func binding(_ step: Int) -> HotkeyBinding {
            let hold = TrainerHeldHotkey(owner: { peer.enabled ? peer.generation : nil },
                                         ready: { peer.pending == nil && !peer.occupied },
                                         step: { peer.receive(step, receipt: $0) })
            return HotkeyBinding(actionID: "speed", chord: shortcut.chord, hold: hold, captureOwner: shortcut.captureOwner)
        }
        var ordinaryPresses = 0
        adapter.add(1, binding(10)) { fatalError("speed used one-shot delivery") }
        adapter.add(2, binding(-10)) { fatalError("speed used one-shot delivery") }
        adapter.add(3, shortcut) { ordinaryPresses += 1 }
        defer { for id in [UInt32(1), 2, 3] { adapter.remove(id) } }

        // Send Carbon hotkey-shaped edges directly to this synthetic target.
        // This does not reserve or emit any keyboard input for the user session.
        @discardableResult
        func edge(_ kind: UInt32, _ id: UInt32, signature source: OSType? = nil) -> OSStatus {
            var event: EventRef?
            precondition(CreateEvent(nil, OSType(kEventClassKeyboard), kind, GetCurrentEventTime(), 0, &event) == noErr)
            guard let event else { fatalError("unable to construct synthetic Carbon hotkey") }
            defer { ReleaseEvent(event) }
            var identity = EventHotKeyID(signature: source ?? signature, id: id)
            precondition(SetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           MemoryLayout<EventHotKeyID>.size, &identity) == noErr)
            return SendEventToEventTarget(event, target)
        }

        func pump(_ seconds: TimeInterval = 0.1) {
            RunLoop.current.run(until: Date().addingTimeInterval(seconds))
        }
        func waitFor(_ message: String, _ predicate: () -> Bool) {
            let deadline = Date().addingTimeInterval(2)
            while !predicate() && Date() < deadline { pump(0.01) }
            precondition(predicate(), message + ": \(peer.writes)")
        }

        let down = UInt32(kEventHotKeyPressed), up = UInt32(kEventHotKeyReleased)
        // A profile load without a shortcut table, a target transition or
        // a new item can replace the control without changing its chord.
        func report(_ item: String, enabled: Bool, selected: String = "A", latched: Bool = false) {
            let controls: [String: Any] = [
                "enabled": ["value": enabled, "binding": ["item": item]],
                "pick": ["latched": latched],
                "item": ["selected": selected, "choices": [["id": "A"], ["id": "B"]]],
            ]
            model.applyBackendPayload(["workbench": ["connected": false, "controls": controls]])
            precondition(model.state != nil)
        }
        report("first", enabled: false)
        var taps = [Int]()
        var episode = 0
        adapter.add(4, shortcut) { taps.append(episode) }
        func queueTap(before change: () -> Void) {
            episode += 1
            precondition(edge(down, 4) == noErr)
            change()
            var drained = false
            DispatchQueue.main.async { drained = true }
            waitFor("one-shot tap did not cross main-queue barrier") { drained }
        }
        queueTap { report("second", enabled: false) }
        queueTap {
            model.applyManagementReply(BackendReply(requestID: "load", command: "load_profile",
                hostProtocolVersion: 6, moduleProtocolVersion: 1, gameID: "stub", operation: .init(key: "load"),
                announceSuccess: false, success: true, projectedResult: [:], projectedState: nil, deferredBody: nil,
                failure: nil, targetScope: .independent, hello: nil, save: nil, managementPayload: nil))
        }
        queueTap { model.services.session.invalidateTargetObservation() }
        queueTap { report("second", enabled: true) }
        queueTap {}
        precondition(taps == [4, 5], "tap transferred to a new owner or lost on an ordinary refresh: \(taps)")
        adapter.remove(4)

        // The same control can switch items or go from Add to Cancel.
        let row = model.workbench.rows[1]
        var actions: [TrainerPackModel.ActionIntent] = []
        adapter.add(4, model.shortcutBinding(model.shortcuts.entries[1])) { actions.append(model.actionIntent(row)) }
        model.shortcutSettingsPresented = true
        queueTap { model.shortcutSettingsPresented = false }
        queueTap { report("second", enabled: true, selected: "B") }
        queueTap { report("second", enabled: true, selected: "B", latched: true) }
        precondition(actions.isEmpty, "queued tap escaped shortcut settings, changed picks or reversed an action")
        let current = model.actionIntent(row)
        precondition(current.picks["item"] == "B" && current.latched)
        queueTap { report("second", enabled: false, selected: "B", latched: true) }
        queueTap {}
        precondition(actions == [current, current], "ordinary refresh or fresh tap lost the current action")
        adapter.remove(4)

        // Session observation can change even when the speed control and
        // its registration survive, including before first dispatch.
        precondition(edge(down, 1) == noErr && edge(up, 1) == noErr)
        model.services.session.invalidateTargetObservation()
        var heldTapDrained = false
        DispatchQueue.main.async { heldTapDrained = true }
        waitFor("speed tap did not cross main-queue barrier") { heldTapDrained }
        precondition(peer.writes.isEmpty, "old queued speed tap crossed a target change")

        precondition(edge(down, 1, signature: signature + 1) == OSStatus(eventNotHandledErr))
        precondition(edge(down, 99) == OSStatus(eventNotHandledErr))
        precondition(edge(down, 3) == noErr && edge(up, 3) == OSStatus(eventNotHandledErr))
        precondition(edge(down, 1) == noErr)
        waitFor("first press did not send one 10-point step") { peer.writes == [110] }
        precondition(edge(down, 1) == noErr && edge(up, 2) == noErr)
        pump()
        precondition(peer.writes == [110] && ordinaryPresses == 1)

        // An ordinary one-shot edge was valid when received. Removing its
        // registration before the main-queue delivery must retire that tap.
        precondition(edge(down, 3) == noErr)
        adapter.remove(3)
        var ordinaryRetirementDrained = false
        DispatchQueue.main.async { ordinaryRetirementDrained = true }
        waitFor("ordinary retirement did not cross main-queue barrier") { ordinaryRetirementDrained }
        precondition(ordinaryPresses == 1, "ordinary action ran after unregister")

        // Reusing an ID must not forward an earlier edge to a replacement.
        var replacementPresses = 0
        adapter.add(3, shortcut) { ordinaryPresses += 1 }
        precondition(edge(down, 3) == noErr)
        adapter.remove(3)
        adapter.add(3, shortcut) { replacementPresses += 1 }
        var ordinaryReplacementDrained = false
        DispatchQueue.main.async { ordinaryReplacementDrained = true }
        waitFor("ordinary replacement did not cross main-queue barrier") { ordinaryReplacementDrained }
        precondition(ordinaryPresses == 1 && replacementPresses == 0, "retired tap reached old or replacement registration")
        precondition(edge(down, 3) == noErr && edge(up, 3) == OSStatus(eventNotHandledErr))
        waitFor("replacement did not receive a new tap") { replacementPresses == 1 }
        peer.occupied = true
        peer.acknowledge()
        pump()
        precondition(peer.writes == [110], "temporary transport occupation cancelled or admitted a step")
        peer.occupied = false
        waitFor("first receipt did not admit exactly one repeat after transport cleared") { peer.writes == [110, 120] }
        pump()
        precondition(peer.writes == [110, 120])
        peer.acknowledge()
        waitFor("second receipt did not admit exactly one repeat") { peer.writes == [110, 120, 130] }
        precondition(edge(up, 1) == noErr)
        peer.acknowledge()
        pump()
        precondition(peer.writes == [110, 120, 130], "speed wrote after key-up")

        // A quick up before main-queue dispatch is one existing tap, not a hold.
        precondition(edge(down, 2) == noErr && edge(up, 2) == noErr)
        waitFor("quick down/up lost its single decrease") { peer.writes == [110, 120, 130, 120] }
        peer.acknowledge()
        pump()
        precondition(peer.writes.last == 120 && peer.writes.count == 4)

        precondition(edge(down, 1) == noErr)
        waitFor("owner-change episode did not start") { peer.writes.count == 5 }
        peer.generation += 1
        peer.acknowledge()
        pump()
        precondition(peer.writes == [110, 120, 130, 120, 130], "old owner repeated into its replacement")
        precondition(edge(up, 1) == noErr)

        precondition(edge(down, 2) == noErr)
        waitFor("disablement episode did not start") { peer.writes.count == 6 }
        // No timer can sample the transient disabled state: the same
        // synchronous event disables, restores, and releases the receipt.
        peer.enabled = false
        adapter.invalidateHold(2)
        peer.enabled = true
        peer.acknowledge()
        precondition(edge(down, 2) == noErr) // an old repeated down before key-up
        pump()
        precondition(peer.writes.count == 6, "old hold resumed after disablement")
        precondition(edge(up, 2) == noErr)

        // An old quick tap awaiting main-queue dispatch must also be retired.
        // The barrier runs after dispatch even if a loaded runner delays it.
        precondition(edge(down, 2) == noErr && edge(up, 2) == noErr)
        peer.enabled = false
        adapter.invalidateHold(2)
        peer.enabled = true
        var queuedTapDrained = false
        DispatchQueue.main.async { queuedTapDrained = true }
        waitFor("queued tap did not cross main-queue barrier") { queuedTapDrained }
        precondition(peer.writes.count == 6, "old queued tap reached the restored owner")

        peer.enabled = false
        precondition(edge(down, 1) == noErr)
        peer.enabled = true
        pump()
        precondition(peer.writes.count == 6, "a press made while disabled reached a newly enabled owner")
        precondition(edge(up, 1) == noErr)

        precondition(edge(down, 1) == noErr)
        waitFor("refusal episode did not start") { peer.writes.count == 7 }
        peer.acknowledge(false)
        pump()
        precondition(peer.writes.count == 7, "a refused receipt was retried during hold")
        precondition(edge(up, 1) == noErr)

        precondition(edge(down, 1) == noErr)
        waitFor("unregister episode did not start") { peer.writes.count == 8 }
        adapter.remove(1)
        peer.acknowledge()
        pump()
        precondition(edge(down, 1) == OSStatus(eventNotHandledErr) && peer.writes.count == 8)
        precondition(edge(down, 2) == noErr)
        waitFor("target-change episode did not start") { peer.writes.count == 9 }
        model.services.session.invalidateTargetObservation()
        peer.acknowledge()
        pump()
        precondition(peer.writes.count == 9, "held speed repeated across a target change")
        precondition(edge(up, 2) == noErr)
        print("host_registered_speed_hold_receipts_ok")
    }
}
