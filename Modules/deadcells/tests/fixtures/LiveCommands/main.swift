
import Foundation

final class FakeRoute: DeadCellsLiveRoute {
    var sequence: UInt64 = 0
    var fenced = false
    var unresolved: [DeadCellsUnresolvedEffect] = []
    var pid: Int32 = 1234

    private func exchange(_ object: [String: Any]) -> [String: Any] {
        if fenced {
            return ["failure": ["code": "earlier_action", "presentation": "host.backend.error.earlierOutcomeUnresolved"]]
        }
        let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        print(String(decoding: data, as: UTF8.self))
        fflush(stdout)
        let line = readLine()!
        return try! JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
    }

    private func failure(_ reply: [String: Any]) -> WorkerFailure? {
        guard let raw = reply["failure"] as? [String: Any] else { return nil }
        if raw["code"] as? String == "earlier_action" {
            return WorkerFailure("outcome_unknown", "host.backend.error.earlierOutcomeUnresolved")
                .aboutEarlierAction(requestID: unresolved.last?.requestID)
        }
        return WorkerFailure(raw["code"] as! String, raw["presentation"] as! String)
    }

    func observe(attaching: Bool) throws -> DeadCellsLiveRead {
        sequence += 1
        let reply = exchange(["call": "observe", "sequence": Int(sequence), "attaching": attaching])
        if let failure = failure(reply) { throw failure }
        if let phase = reply["phase"] as? String {
            return phase == "waiting" ? .waiting(pid: pid) : .stopped
        }
        let text = reply["receipt"] as! String
        guard let receipt = DeadCellsLiveReceipt(text, sequence: sequence),
              let observation = DeadCellsLiveObservation(tokens: receipt.rawTokens, sequence: receipt.sequence),
              observation.outcome == "-" || observation.outcome == "blocked" else {
            throw WorkerFailure("observation_unavailable", "host.backend.error.observationUnavailable")
        }
        return .ready(pid: pid, receipt: receipt)
    }

    func perform(_ request: DeadCellsLiveRequest,
                 verdict: @escaping (DeadCellsLiveReceipt) -> DeadCellsLiveVerdict) throws -> DeadCellsLiveRead {
        sequence += 1
        let reply = exchange([
            "call": "perform", "sequence": Int(sequence), "method": request.method,
            "operation": Int(request.operation), "value": Int(request.value), "run": Int(request.run),
            "target": Int(request.target), "recoverable": request.recoverableID == "host-request",
            "payload": request.payload.map { String(format: "%02x", $0) }.joined(),
            "proofContext": request.recoveryContext?.base64EncodedString() as Any,
        ])
        if let failure = failure(reply) {
            if failure.outcomeUnknown && !failure.earlierAction {
                remember(request)
                fenced = true
            }
            throw failure
        }
        let text = reply["receipt"] as! String
        guard let receipt = DeadCellsLiveReceipt(text, sequence: sequence) else {
            throw terminalUnconfirmed(request)
        }
        let verdict = verdict(receipt)
        // Whatever this worker may settle, a later one must be able to prove.
        if let id = request.recoverableID {
            let recovered = DeadCellsLiveObservation.provenRetainedReceipt(
                Data(text.utf8), method: request.method, requestID: id, sequence: sequence,
                proofContext: request.recoveryContext)
            switch verdict {
            case .stale, .contradicted: break
            case .mismatch:
                // A present caller can diagnose an adjusted/unchanged
                // readback. A lost caller cannot relabel it as confirmed.
                precondition(recovered == nil, text)
            case .targetChanged, .refused:
                // An explicit refusal is definite; a nominally successful
                // native token contradicted by the selected-effect witness is not.
                precondition((recovered != nil) == (receipt.outcome != "ok"), text)
            case .accepted:
                precondition(recovered != nil, text)
            }
        }
        switch verdict {
        case .accepted:
            return .ready(pid: pid, receipt: receipt)
        case .stale:
            throw DeadCellsLiveStale(pid: pid, receipt: receipt)
        case .targetChanged(let failure), .mismatch(let failure):
            throw DeadCellsLiveMismatch(pid: pid, receipt: receipt, failure: failure, stateful: true)
        case .refused(let failure):
            throw DeadCellsLiveMismatch(pid: pid, receipt: receipt, failure: failure, stateful: false)
        case .contradicted:
            throw terminalUnconfirmed(request)
        }
    }

    private func remember(_ request: DeadCellsLiveRequest) {
        unresolved.append(.init(method: request.method, requestID: request.requestID,
                                affectsPreferences: request.affectsPreferences))
    }

    private func terminalUnconfirmed(_ request: DeadCellsLiveRequest) -> WorkerFailure {
        remember(request)
        return WorkerFailure("outcome_unknown", "host.backend.error.targetOutcomeUnknown").asCompletedUnconfirmed
    }

    func unresolvedEffects() throws -> [DeadCellsUnresolvedEffect] { unresolved }

    func runs(_ pid: Int32) -> Bool { pid == self.pid && exchange(["call": "runs"])["running"] as? Bool == true }

    func launch() throws { _ = exchange(["call": "launch"]) }

    func close() {}
}

func emit(_ object: [String: Any]) {
    let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    print(String(decoding: data, as: UTF8.self))
    fflush(stdout)
}

// Exercise the production gate in the existing portable commands fixture.
// Controlling its delivery queue makes the old-subscription race deterministic.
func checkReadyLifecycleScoping() {
    let delivery = DispatchQueue(label: "fixture.ready-delivery")
    let lifecycle = WorkerMailboxLifecycle(delivery: delivery)
    var events: [String] = []
    var current = true
    lifecycle.setEmitter { token, sequence, signal in
        events.append("\(token):\(sequence):\(signal.rawValue)")
    }
    func request(_ pid: Int32?, running: Bool = true) -> BackendLifecycleRequest {
        .init(subscription: UUID(), running: running, pid: pid)
    }
    func row(_ request: BackendLifecycleRequest, _ sequence: UInt64, _ signal: BackendLifecycleSignal) -> String {
        "\(request.subscription):\(sequence):\(signal.rawValue)"
    }
    func drain() { delivery.sync {} }
    func wake(_ lease: WorkerMailboxLifecycle.Lease) { lifecycle.receive(.runtimeReady, from: lease); drain() }
    let first = request(100)
    precondition(lifecycle.observe(first))
    let a = lifecycle.installLease(pid: 100, current: { current }) { $0 }
    wake(a)
    precondition(events == [row(first, 1, .observationAvailable), row(first, 2, .runtimeReady)])
    precondition(lifecycle.observe(first))
    precondition(events.count == 2)

    // Hold the queued old-subscription event across a target update with the
    // same PID. The new subscription must not inherit it or skip a sequence.
    delivery.suspend()
    lifecycle.receive(.runtimeReady, from: a)
    let renewed = request(100)
    precondition(lifecycle.observe(renewed))
    delivery.resume()
    drain()
    precondition(Array(events.suffix(1)) == [row(renewed, 1, .observationAvailable)])
    precondition(events.count == 3)
    wake(a)
    precondition(events.last == row(renewed, 2, .runtimeReady))
    current = false
    wake(a)
    precondition(events.count == 4, "invalid process lifetime emitted readiness")
    current = true

    // An unidentified replacement cannot inherit any old lease's event.
    // Even a new lease must wait for the Host to identify its exact PID.
    let replacement = request(nil)
    precondition(lifecycle.observe(replacement))
    wake(a)
    precondition(events.count == 5)
    let b = lifecycle.installLease(pid: 200, current: { current }) { $0 }
    lifecycle.retireLease(a) // delayed cleanup cannot retire the new lease
    wake(a)
    precondition(events.count == 5)
    wake(b)
    precondition(events.count == 5, "an unidentified subscription received readiness")
    // The one-shot hint was already observed, before the Worker saw the
    // matching sideband update. Never publish it under the obsolete nil token.
    let replacementIdentified = request(200)
    precondition(lifecycle.observe(replacementIdentified))
    drain()
    precondition(Array(events.suffix(2)) == [row(replacementIdentified, 1, .observationAvailable),
                                            row(replacementIdentified, 2, .runtimeReady)])

    // A pending hint can't survive retirement while its delivery is queued.
    delivery.suspend()
    lifecycle.receive(.runtimeReady, from: b)
    lifecycle.retireLease(b)
    let c = lifecycle.installLease(pid: 200, current: { current }) { $0 }
    delivery.resume()
    drain()
    precondition(events.count == 7)
    wake(c)
    precondition(events.last == row(replacementIdentified, 3, .runtimeReady))

    // An installed mailbox may report readiness before Host discovery. Keep
    // only that candidate's hint and release it once an exact PID is known.
    let stopped = request(nil, running: false)
    precondition(lifecycle.observe(stopped))
    lifecycle.retireLease(c)
    let early = lifecycle.installLease(pid: 300, current: { current }) { $0 }
    wake(early)
    precondition(events.last == row(stopped, 1, .observationAvailable))
    let wrong = request(999)
    precondition(lifecycle.observe(wrong))
    drain()
    precondition(events.last == row(wrong, 1, .observationAvailable))
    let identified = request(300)
    precondition(lifecycle.observe(identified))
    drain()
    precondition(Array(events.suffix(2)) == [row(identified, 1, .observationAvailable), row(identified, 2, .runtimeReady)])
    lifecycle.retireLease(early)
    let discovering = request(nil)
    precondition(lifecycle.observe(discovering))
    let d = lifecycle.installLease(pid: 400, current: { current }) { $0 }
    let discovered = request(400)
    precondition(lifecycle.observe(discovered))
    drain()
    precondition(events.last == row(discovered, 1, .observationAvailable))
    wake(d)
    precondition(events.last == row(discovered, 2, .runtimeReady))
    lifecycle.retireLease(d)
    // Deterministically queue a one-shot wake before the watcher acknowledges
    // the new exact PID. The valid pending hint must use only that new token.
    let lateDiscovery = request(nil)
    precondition(lifecycle.observe(lateDiscovery))
    let e = lifecycle.installLease(pid: 500, current: { current }) { $0 }
    delivery.suspend()
    lifecycle.receive(.runtimeReady, from: e)
    let lateIdentified = request(500)
    precondition(lifecycle.observe(lateIdentified))
    delivery.resume()
    drain()
    precondition(Array(events.suffix(3)) == [row(lateDiscovery, 1, .observationAvailable),
                                            row(lateIdentified, 1, .observationAvailable),
                                            row(lateIdentified, 2, .runtimeReady)])
    // A hint during installation has no Host authority. A failing candidate
    // must not revoke an intervening successful lease or emit its stale hint.
    enum InstallRefusal: Error { case failed }
    var successor: WorkerMailboxLifecycle.Lease?
    let before = events.count
    do {
        let _: Void = try lifecycle.installLease(pid: 500, current: { current }) { candidate in
            lifecycle.receive(.mainMenu, from: candidate)
            drain()
            precondition(events.count == before)
            successor = lifecycle.installLease(pid: 500, current: { current }) { $0 }
            throw InstallRefusal.failed
        }
        preconditionFailure("fixture install must fail")
    } catch InstallRefusal.failed {} catch { preconditionFailure("unexpected fixture failure") }
    drain()
    precondition(events.count == before)
    wake(successor!)
    precondition(events.last == row(lateIdentified, 3, .runtimeReady))
    let total = events.count
    lifecycle.stop()
    wake(e)
    precondition(events.count == total)
    print("deadcells_ready_lifecycle_scoping_ok")
}

// Feed the real Pack projection current typed observations. No prior choice
// list can supply authority for another process, run, profile or wardrobe.
func checkWardrobeChoiceScope() {
    let pack = DeadCellsPackSession { [:] }, prefs = DeadCellsPreferences()
    let catalog = DeadCellsLiveCatalog(rows: [
        "item": [["id": "Coat", "name": "Coat", "group": 13, "dlc": "one"],
                 ["id": "Head", "name": "Head", "group": 14, "dlc": "two"]],
        "skin": [["item": "Coat", "group": 1, "head": true]], "customHead": [["item": "Head"]],
    ], names: [:])
    let witness = DeadCellsLiveObservation.WardrobeWitness(generation: 7, outfitID: "Coat", headID: "Head")
    func state(pid: Int32 = 31, run: Int = 27, profile: Int = 4, generation: Int = 7,
               outfit: String = "Coat", dlc: [String] = ["one", "two"]) -> DeadCellsLiveState {
        deadCellsFixtureState(pid: pid, run: run, profile: profile,
            wardrobe: .init(generation: generation, outfitID: outfit, headID: "Head"), dlc: dlc, catalog: catalog)
    }
    func page(_ state: DeadCellsLiveState) -> WorkbenchState {
        let result = pack.errorState(state, prefs: prefs)!
        return try! JSONDecoder().decode(WorkbenchState.self,
            from: JSONSerialization.data(withJSONObject: result.fields["workbench"]!.foundation(exactIntegers: true)))
    }
    func lists(_ page: WorkbenchState) -> [[String]] {
        ["wearOutfitChoice", "wearHeadChoice"].map { page.controls[$0]?.choices?.map(\.id) ?? [] }
    }
    let expected = [["Coat"], ["Head"]], empty: [[String]] = [[], []]
    let baseline = page(state())
    precondition(lists(baseline) == expected && lists(page(state(dlc: ["two", "one"]))) == expected)
    for fresh in [state(pid: 32), state(run: 28), state(generation: 8)] {
        let next = page(fresh)
        precondition(lists(next) == expected && next.controls["wearOutfit"]?.binding != baseline.controls["wearOutfit"]?.binding)
    }
    precondition(lists(page(state(profile: 5))) == expected)
    precondition(lists(page(state(dlc: ["one"]))) == [["Coat"], []])
    precondition(lists(page(state(outfit: "Other"))) == empty)
    precondition(lists(page(.waiting(pid: 31))) == empty)
    precondition(lists(page(deadCellsFixtureState(pid: 31, run: 27, profile: 4, catalog: catalog))) == empty)
    precondition(lists(page(deadCellsFixtureState(pid: 31, run: 27, profile: 4, wardrobe: witness, catalog: catalog))) == empty)
    precondition(lists(page(state())) == expected)
}

if CommandLine.arguments[1] == "--layout-reports" {
    let data = try JSONSerialization.data(withJSONObject: deadCellsLayoutReports(), options: [.sortedKeys])
    FileHandle.standardOutput.write(data)
    exit(0)
}

if CommandLine.arguments[1] == "--runtime-ready-lifecycle" {
    checkReadyLifecycleScoping()
    checkWardrobeChoiceScope()
    exit(0)
}

let raw = try JSONSerialization.jsonObject(
    with: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))) as! [String: Any]
let catalog = DeadCellsLiveCatalog(rows: raw["rows"] as! DeadCellsLiveCatalog.Rows,
                                   names: raw["names"] as! DeadCellsLiveCatalog.Languages)
let route = FakeRoute()
let controller = DeadCellsLiveController(route: route) { catalog }
var preferences = DeadCellsPreferences()
let pack = DeadCellsPackSession { [:] }

// Expose typed native evidence only to these existing packet vectors.
func fixtureReply(_ state: DeadCellsLiveState, command: String, params: [String: Any]) -> WorkerReply {
    var live: [String: Any] = ["phase": state.phase.rawValue, "rows": []]
    live["pid"] = state.pid.map { Int($0) }
    if let presentation = state.presentation, let pid = state.pid {
        live = presentationEvidence(presentation, pid: pid)
        let observation = presentation.observation
        if command == "live_state", params.isEmpty, preferences.preferencesPending { live["preferencesPending"] = true }
        if command == "live_encounter", params["action"] as? String == "teleporters" { live["activatedTeleporters"] = Int(observation.detail) }
        if command == "live_encounter", params["action"] as? String == "exit" { live["exitReached"] = observation.detail }
        if command == "live_refresh_shop", let reroll = observation.shopReroll {
            live["shopReroll"] = ["previousUses": reroll.previous, "remainingUses": reroll.remaining]
        }
        if command == "live_restock_shop", let stocked = Int(observation.detail) { live["shopRestock"] = ["stocked": stocked] }
    }
    live["metricPreEntry"] = state.preEntry?.reportValue.foundation
    return WorkerReply(["live": live, "connected": state.phase == .ready, "desired": preferences.desired], scope: state.scope)
}

while let line = readLine() {
    let request = try JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
    let command = request["command"] as! String
    let params = request["params"] as? [String: Any] ?? [:]
    do {
        let reply: WorkerReply
        switch command {
        case "fixture_pid":
            let next = params["pid"] as! Int32
            if route.pid != next { route.pid = next; route.fenced = false; route.unresolved = [] }
            emit(["ok": true])
            continue
        case "prove":
            let record = DeadCellsLiveObservation.provenRetainedReceipt(
                Data((params["receipt"] as! String).utf8), method: params["method"] as! String,
                requestID: "lost", sequence: 3,
                proofContext: (params["proofContext"] as? String).flatMap { Data(base64Encoded: $0) })
            emit(["proven": record.map { $0 as Any } ?? NSNull()])
            continue
        case let name where name.hasPrefix("pack_"):
            reply = try pack.perform(WorkerInvocation(id: "host-request", command: name,
                                                       params: try params.mapValues(BackendValue.init)),
                                     controller: controller, prefs: &preferences)
        case "status": reply = preferences.observation()
        case "restore_desired": reply = try preferences.restore(params)
        case "set_desired": reply = try preferences.set(params)
        case "disable_all": reply = preferences.commit(DeadCellsPreferences.defaults)
        default:
            guard let liveCommand = DeadCellsLiveCommand(rawValue: command) else { throw DeadCellsPreferences.invalid }
            reply = fixtureReply(try controller.dispatch(liveCommand, params: params, requestID: "host-request",
                                                           preferences: &preferences), command: command, params: params)
        }
        emit(["ok": true, "result": reply.payload, "target": reply.target, "desired": preferences.desired])
    } catch let failure as WorkerFailure {
        var payload: [String: Any] = ["ok": false, "error": failure.fields, "desired": preferences.desired,
                                       "completedUnconfirmed": failure.completedUnconfirmed,
                                       "earlierAction": failure.earlierAction]
        payload["earlierRequestID"] = failure.earlierRequestID
        let state = controller.stateForError()
        if command.hasPrefix("pack_"), let projected = pack.errorState(state, prefs: preferences) {
            let reply = WorkerReply(projected.fields.mapValues(\.foundation), scope: projected.target)
            payload["state"] = reply.payload
            payload["stateTarget"] = reply.target
        } else if let state {
            let reply = fixtureReply(state, command: command, params: params)
            payload["state"] = reply.payload
            payload["stateTarget"] = reply.target
        }
        emit(payload)
    } catch {
        emit(["ok": false, "error": ["code": "operation_failed",
                                     "presentation": "host.backend.error.operationFailed"],
              "desired": preferences.desired])
    }
}
