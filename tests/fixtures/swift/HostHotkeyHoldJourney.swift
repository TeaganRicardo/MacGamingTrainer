import AppKit
import Carbon
import Foundation

@MainActor
enum HostHotkeyHoldJourney {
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
        let peer = Peer()
        func binding(_ step: Int) -> TrainerHeldHotkey {
            TrainerHeldHotkey(owner: { peer.enabled ? peer.generation : nil },
                              ready: { peer.pending == nil && !peer.occupied },
                              step: { peer.receive(step, receipt: $0) })
        }
        var ordinaryPresses = 0
        adapter.add(1, action: { fatalError("speed used one-shot delivery") }, hold: binding(10))
        adapter.add(2, action: { fatalError("speed used one-shot delivery") }, hold: binding(-10))
        adapter.add(3, action: { ordinaryPresses += 1 }, hold: nil)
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
        adapter.add(3, action: { ordinaryPresses += 1 }, hold: nil)
        precondition(edge(down, 3) == noErr)
        adapter.remove(3)
        adapter.add(3, action: { replacementPresses += 1 }, hold: nil)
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
        print("host_registered_speed_hold_receipts_ok")
    }
}
