import Foundation
import Observation

private let fixtureSetEnabled = TrainerCommandRule(name: "set_enabled", timeoutSeconds: 6,
    requiresTrustedTarget: true, requiresTargetOwnership: true, supportsOfflineIntent: true)
private let fixtureDiagnostics = TrainerCommandRule(name: "diagnostics", timeoutSeconds: 6,
    requiresTrustedTarget: false, requiresTargetOwnership: false, supportsOfflineIntent: false)

func fail(_ message: String) -> Never {
    fputs("FAIL: \(message)\n", stderr)
    exit(1)
}

private func waitUntil(_ seconds: TimeInterval, _ predicate: @escaping () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if predicate() { return true }
        RunLoop.current.run(until: Date().addingTimeInterval(0.01))
    }
    return predicate()
}

// A freshly spawned worker must start Python and begin reading stdin before it
// can answer anything, and that startup is variable rather than a fixed cost:
// it has been measured anywhere from ~0.15s on an idle machine to ~1.0s while
// the machine was busy. A request timeout or a wait budget at or below ~1s
// therefore races process startup instead of exercising the client -- with 1.0s
// budgets this suite failed roughly one run in six on a loaded machine, and
// widening the wait budgets alone did not help because the client's own request
// timeout fired first. requestTimeout matches the client's documented default.
private let requestTimeout: TimeInterval = 6.0
private let waitBudget: TimeInterval = 4.0

/// Check the invalidations a mounted control would receive, without
/// depending on the speed of a particular machine.
private func trackInvalidation(_ read: () -> Void) -> () -> Bool {
    let changed = DispatchSemaphore(value: 0)
    withObservationTracking(read, onChange: { changed.signal() })
    return { changed.wait(timeout: .now()) == .success }
}

/// Keep the transport and registration alive while the fixture replaces
/// a control's readiness or binding.
@MainActor
private func checkQueuedPackControls(_ session: TrainerBackendSession, descriptor: GameModuleDescriptor,
                                     root: URL, edits: () -> [[String: Any]]) throws {
    let services = TrainerModuleServices(descriptor: descriptor, session: session,
        logSink: TrainerLogSink(gameID: descriptor.id, homeDirectory: root),
        targetObservation: TrainerTargetObservation(isRunning: false, launchGeneration: 0))
    let declaration = #"""
    {"workbenchVersion":1,"session":{"refresh":{"command":"status"},
       "connect":{"command":"fixture_edit","params":{"session":"connect"}},
       "disconnect":{"command":"fixture_edit","params":{"session":"disconnect"}},
       "deferAutomaticConnectUntilReady":{"ready":["roomLoaded"],"reset":["roomTransitionStarted"]},
       "disableAll":{"command":"fixture_edit","params":{"session":"disable"}}},
     "management":{"maintenance":[{"id":"cleanup","title":"stub.cleanup","icon":"shield",
                                   "confirm":"stub.review","action":{"command":"fixture_edit"}}]},
     "sections":[{"id":"values","title":"stub.values","icon":"chart","groups":[{"kind":"rows","rows":[
       {"kind":"toggle","id":"enabled","title":"stub.enabled","icon":"shield","shortcut":true,
        "multiplier":{"id":"multiplier","percent":{"minimum":25,"maximum":300,"factor":true,"reset":1},
                      "preset":2,"action":{"command":"fixture_edit","valueParam":"value"}},
        "action":{"command":"fixture_edit","valueParam":"value"}},
       {"kind":"action","id":"claim","title":"stub.claim","icon":"gift","button":"stub.claim",
        "action":{"command":"fixture_edit"}},
       {"kind":"action","id":"pick","title":"stub.pick","icon":"gift","button":"stub.add",
        "inputs":[{"kind":"choice","id":"choice","title":"stub.item","param":"picked"}],
        "action":{"command":"fixture_edit"}},
       {"kind":"select","id":"subject","title":"stub.subject","icon":"gift",
        "action":{"command":"fixture_edit","valueParam":"value"}},
       {"kind":"percent","id":"rate","title":"stub.rate","icon":"gift",
        "percent":{"minimum":25,"maximum":300,"factor":true,"reset":null},
        "action":{"command":"fixture_edit","valueParam":"value"},
        "pairedAction":{"id":"generate","button":"stub.add","action":{"command":"fixture_edit"}}}
     ]},{"kind":"rows","rows":[
       {"kind":"speed","id":"speed","title":"stub.speed","icon":"speedometer",
        "action":{"command":"fixture_edit","valueParam":"value"}}
     ]},{"kind":"metrics","metrics":[
       {"id":"current","style":"vital","title":"stub.current","icon":"heart",
        "edit":{"count":{"minimum":1,"maximum":1000},"action":{"command":"fixture_edit","valueParam":"value"}},
        "maximumEdit":{"id":"maximum","title":"stub.maximum","count":{"minimum":1,"maximum":1000},
                       "action":{"command":"fixture_edit","valueParam":"value"}}},
       {"id":"relative","style":"percent","title":"stub.relative","icon":"chart",
        "edit":{"percent":{"minimum":25,"maximum":300,"factor":true,"reset":1},
                "action":{"command":"fixture_edit","valueParam":"value"}},
        "relative":{"measurement":"stub.setting","resetTitle":"stub.reset","clearTitle":"stub.clear",
                    "clear":{"id":"clear","action":{"command":"fixture_edit"}}}}
     ]}]}]}
    """#
    let commands = try TrainerCommandAdmissionTable(packCommands: ["status", "read", "fixture_edit"].map { name in
        // Some games read through the live route, so that a new scene also drops a queued read.
        TrainerCommandRule(name: name, timeoutSeconds: requestTimeout, requiresTrustedTarget: name == "status",
                           requiresTargetOwnership: false, supportsOfflineIntent: false, pureObservation: name != "fixture_edit")
    })
    let model = TrainerPackModel(workbench: try JSONDecoder().decode(GamePackWorkbench.self, from: Data(declaration.utf8)),
        commands: commands, services: services)
    let key = model.shortcutBinding(model.shortcuts.entries[0])
    let row = model.workbench.rows[0]
    func report(blocked: Bool = false, owner: String? = nil, selected: String? = "A",
                latched: Bool = false, refused: Bool = false, includeB: Bool = true, fallback: Bool = false,
                subject: [String: Any]? = nil, other: String = "B",
                update: (id: String, fields: [String: Any])? = nil, withoutReading: String? = nil,
                connected: Bool = false, waiting: Bool = false) {
        var controls: [String: [String: Any]] = [
            "enabled": ["value": false], "claim": [:], "speed": ["value": 1], "rate": ["value": 1], "generate": [:],
            "pick": ["latched": latched],
            "choice": ["choices": includeB ? [["id": "A"], ["id": other]] : [["id": "A"]]],
            "subject": subject ?? ["value": "A", "choices": [["id": "A"], ["id": "B"]]],
            "current": ["value": 12, "maximum": 21], "maximum": ["value": 21], "multiplier": ["value": 1],
            "relative": ["value": 1], "clear": [:], "cleanup": [:],
        ]
        if blocked { controls["enabled"]?["issue"] = ["key": "stub.disabled"] }
        if let selected { controls["choice"]?["selected"] = selected }
        if fallback {
            controls["pick"]?["latched"] = true
            controls["choice"]?["selected"] = "retired"
            controls["choice"]?["value"] = "A"
        }
        if refused { controls["pick"]?["issue"] = ["key": "stub.disabled"] }
        if let update { controls[update.id]?.merge(update.fields) { _, new in new } }
        if let withoutReading { controls[withoutReading]?["value"] = nil }
        if let owner { for id in controls.keys where id != "choice" { controls[id]?["binding"] = ["item": owner] } }
        model.applyBackendPayload(["workbench": ["connected": connected, "waiting": waiting, "controls": controls]])
        guard model.state != nil else { fail("invalid queue fixture report") }
    }
    func choices(_ value: String) {
        model.applyBackendPayload(["workbench": ["connected": false,
            "controls": ["subject": ["list": "shared"]], "lists": ["shared": [["id": value]]]]])
    }
    let composed = "é", decomposed = "e\u{301}"
    choices(composed)
    let selectionChanged = trackInvalidation { _ = model.choices("subject") }
    choices(decomposed)
    guard selectionChanged(), model.choices("subject").first?.id.utf8.elementsEqual(decomposed.utf8) == true else {
        fail("a shared menu replacement with a new wire ID did not reach its reader")
    }
    let appeared = trackInvalidation { _ = model.number("current") }
    report()
    guard appeared() else { fail("first reading was not published") }
    // The same report again is not news to anyone.
    let pageChanged = trackInvalidation {
        for group in model.workbench.sections.flatMap(\.groups) {
            guard case .rows(let rows) = group else { continue }
            for row in rows { _ = (model.unavailableReason(row), model.controlGeneration(row.id), model.number(row.id)) }
        }
        _ = (model.number("current"), model.number("maximum"), model.choices("choice"), model.choices("subject"))
    }
    // What the sidebar and the page frame show of this game.
    func trackHost() -> () -> Bool {
        trackInvalidation {
            _ = (model.connected, model.waiting, model.connectionStatus, model.connectionDetailText, model.connectionMode,
                 model.hostActionsEnabled, model.canRefreshFromHost, model.waitingConnectionActivity,
                 model.primaryConnectionAction, model.localDisconnectAvailable, model.hostCurrentIssues)
        }
    }
    let hostChanged = trackHost()
    report()
    guard !pageChanged(), !hostChanged() else { fail("an identical report was published again") }
    let rowChanged = trackInvalidation { _ = (model.togglePresentation(row), model.controlGeneration(row.id)) }
    let amountChanged = trackInvalidation { _ = model.number("current") }
    let maximumChanged = trackInvalidation { _ = model.number("maximum") }
    report(update: ("current", ["value": 13]))
    guard amountChanged(), !maximumChanged(), !rowChanged(), !hostChanged(), model.number("current") == 13 else {
        fail("one changed reading did not invalidate just its own readers")
    }
    let amountLost = trackInvalidation { _ = model.number("current") }
    let ownerRetired = trackInvalidation { _ = model.controlGeneration("current") }
    report(withoutReading: "current")
    guard amountLost(), ownerRetired(), !maximumChanged(), !rowChanged(), model.number("current") == nil else {
        fail("retiring a reading invalidated an unrelated control or kept the stale amount")
    }
    session.send("read", operation: "fixture.read", interaction: .observation, announceSuccess: false)
    guard waitUntil(waitBudget, { session.hasNothingPending }), !rowChanged(), !hostChanged() else {
        fail("an ordinary observation invalidated a separate admitted control or the sidebar")
    }
    session.send("read", operation: "fixture.read", interaction: .barrier, announceSuccess: false)
    guard rowChanged(), model.unavailableReason(row)?.key == "host.workbench.busy" else { fail("barrier was not published") }
    let unblocked = trackInvalidation { _ = model.unavailableReason(row) }
    guard waitUntil(waitBudget, { session.hasNothingPending }), unblocked(), model.unavailableReason(row) == nil else {
        fail("the control remained blocked after its barrier")
    }
    // The last reading above was withdrawn. Bring it back first.
    report()
    let attached = trackHost(), amountKept = trackInvalidation { _ = model.number("current") }
    report(connected: true)
    guard attached(), !amountKept(), model.connected else { fail("a real connection did not reach just the sidebar") }
    let released = trackHost()
    report()
    guard released(), !model.connected else { fail("a real disconnect did not reach the sidebar") }

    // A sidebar request waits behind the page's own work. It is connection
    // activity from the click on, leaves once, and only if it still applies.
    enum Ahead: CaseIterable { case setting, action, sameSession, otherSession }
    for connected in [false, true] {
        for ahead in Ahead.allCases {
            let role = connected ? "disconnect" : "connect"
            report(connected: connected)
            model.following.disconnected = nil
            let before = edits().count
            switch ahead {
            case .setting: model.toggle(row, generation: model.controlGeneration(row.id))
            case .action: session.send("read", operation: "fixture.read", interaction: .barrier, announceSuccess: false)
            case .sameSession, .otherSession:
                session.send("read", operation: "fixture.read", interaction: .observation, announceSuccess: false,
                             reply: { _ in report(connected: ahead == .otherSession ? !connected : connected) })
            }
            guard session.currentStatus.busy, session.currentStatus.connectionActivity == nil,
                  model.hostActionsEnabled, model.canRefreshFromHost else {
                fail("\(ahead) was shown as connection activity or held the sidebar back")
            }
            for _ in 0..<2 {
                if connected { model.disconnectFromHost() } else { model.connectFromHost(reason: .manual) }
            }
            guard session.currentStatus.connectionActivity?.key == "host.\(role)Game",
                  !model.hostActionsEnabled, !model.canRefreshFromHost else {
                fail("a waiting \(role) was not shown behind \(ahead)")
            }
            guard waitUntil(waitBudget, { session.hasNothingPending }), session.currentStatus.connectionActivity == nil else {
                fail("\(role) behind \(ahead) did not settle")
            }
            let sent = edits().dropFirst(before).map { $0["session"] as? String ?? "setting" }
            let applies = ahead != .otherSession
            guard sent == (ahead == .setting ? ["setting"] : []) + (applies ? [role] : []) else {
                fail("\(role) behind \(ahead) was lost, repeated or sent for another session: \(sent)")
            }
            guard (model.following.disconnected != nil) == (connected && applies) else {
                fail("an unsent disconnect still holds the game, or a sent one does not")
            }
        }
    }
    model.following.disconnected = nil

    // A running, unchanged target can report waiting while a sidebar request
    // has the next queue slot. The receipt-driven auto-follow must neither
    // duplicate an admitted Connect nor undo an admitted explicit detach.
    let absentTarget = services.targetObservation
    let runningTarget = TrainerTargetObservation(isRunning: true, launchGeneration: 1, processIdentifier: 42)
    services.targetObservation = runningTarget
    model.following.target = runningTarget
    for connected in [false, true] {
        report(connected: connected)
        let before = edits().count
        model.send("read", params: [:], operation: "fixture.read", interaction: .observation, announceSuccess: false,
                   reply: { _ in report(waiting: true) })
        if connected { model.disconnectFromHost() } else { model.connectFromHost(reason: .manual) }
        guard waitUntil(waitBudget, { session.hasNothingPending }), session.currentStatus.connectionActivity == nil else {
            fail("the same-target waiting receipt did not settle")
        }
        let sent = edits().dropFirst(before).compactMap { $0["session"] as? String }
        guard sent == (connected ? [] : ["connect"]) else {
            fail("the same-target waiting receipt repeated or contradicted the pending connection: \(sent)")
        }
        guard model.isHeld == connected else { fail("the already-detached running target lost the explicit hold") }
        if connected {
            // A later lifecycle observation cannot spend an attach intent
            // while this same running process is explicitly held.
            model.following.signalled = true
            model.askAfterSignal()
            guard waitUntil(waitBudget, { session.hasNothingPending && !model.following.signalled }),
                  edits().count == before, model.isHeld else {
                fail("a lifecycle signal reconnected the explicitly held process")
            }
            report(waiting: true)
            model.connectFromHost(reason: .manual)
            guard waitUntil(waitBudget, { session.hasNothingPending }),
                  edits().dropFirst(before).compactMap({ $0["session"] as? String }) == ["connect"], !model.isHeld else {
                fail("the player could not explicitly connect again")
            }
        }
    }

    // An automatic attach queued by the first reply must recheck the waiting
    // report at dispatch, after work already ahead of it changes the session.
    report()
    let beforeAutomatic = edits().count
    model.send("read", params: [:], operation: "fixture.read", interaction: .observation, announceSuccess: false,
               reply: { _ in report(waiting: true) })
    model.send("read", params: [:], operation: "fixture.read", interaction: .observation, announceSuccess: false,
               reply: { _ in report(connected: true) })
    guard waitUntil(waitBudget, { session.hasNothingPending }), edits().count == beforeAutomatic,
          model.connected, session.currentStatus.connectionActivity == nil else {
        fail("an automatic Connect outlived the waiting report that admitted it")
    }

    // The player's Refresh of a waiting page is that Connect. It is still answered
    // by one read if the report ahead of it makes the Connect unnecessary, also
    // when that report was stale and made the page ask again by itself.
    for (attached, stale) in [(false, false), (true, false), (true, true)] {
        report(waiting: true)
        model.following.connects = false
        let before = edits().count
        var clicked = 0
        let observer = session.observeStatus { previous, status in
            if status.busy, status.operation.key == "host.refreshStatus", status.connectionActivity != nil,
               !previous.busy || previous.operation != status.operation { clicked += 1 }
        }
        model.send("read", params: [:], operation: "fixture.read", interaction: .observation, announceSuccess: false,
                   reply: { _ in
                       report(connected: attached, waiting: !attached)
                       guard stale else { return }
                       model.following.signalled = true
                       model.applyStaleBackendPayload(["workbench": ["connected": true, "controls": [:]]])
                       if model.following.signalled { fail("the stale report did not ask again") }
                   })
        model.refreshFromHost()
        guard waitUntil(waitBudget, { clicked > 0 && session.hasNothingPending && !model.following.hasQuestion }), clicked == 1,
              edits().count == before + (attached ? 0 : 1), model.waitingConnectionActivity == nil else {
            fail("a Refresh of a waiting page was answered \(clicked) times, attached \(attached), after a stale report \(stale)")
        }
        session.removeStatusObserver(observer)
    }
    // That click is about this process and this Worker. A new one drops the
    // Connect too, but must not be asked in the player's name.
    for replacesWorker in [false, true] {
        services.targetObservation = runningTarget
        model.following.target = runningTarget
        report(waiting: true)
        model.following.connects = false
        let before = edits().count
        var clicked = 0
        let observer = session.observeStatus { previous, status in
            if status.busy, status.operation.key == "host.refreshStatus", status.connectionActivity != nil,
               !previous.busy || previous.operation != status.operation { clicked += 1 }
        }
        model.send("read", params: [:], operation: "fixture.read", interaction: .observation, announceSuccess: false)
        model.refreshFromHost()
        guard session.currentStatus.connectionActivity != nil else { fail("the clicked Connect was not queued") }
        if replacesWorker {
            model.backendWillRestart()
        } else {
            services.targetObservation = .init(isRunning: true, launchGeneration: 2, processIdentifier: 43)
            model.hostTargetLifetimeChanged(observation: services.targetObservation)
            session.targetLifetimeChanged()
        }
        var shown = false
        guard waitUntil(waitBudget, {
            shown = shown || model.waitingConnectionActivity != nil
            return session.hasNothingPending && !model.following.hasQuestion && !model.following.asking
        }), clicked == 0, !shown, edits().count == before, session.currentStatus.connectionActivity == nil else {
            fail("a Refresh of a replaced \(replacesWorker ? "Worker" : "process") was carried over \(clicked) times")
        }
        session.removeStatusObserver(observer)
    }
    model.stopWatchingTargetProcess()
    services.targetObservation = absentTarget
    model.following.target = absentTarget

    // A new scene can become readable while other work runs. Its read then has
    // to wait before it may even be queued. The player's own Refresh is shown
    // from the click and always sent; an automatic read shows nothing.
    for connected in [false, true] {
        for clicked in [false, true] {
            let what = "\(clicked ? "a clicked" : "an automatic") read, connected \(connected)"
            model.following.runtimeReadiness = nil
            report(connected: connected)
            var reads = 0, wrong = 0
            let observer = session.observeStatus { previous, status in
                guard status.busy else { return }
                let reading = status.operation.key == "host.refreshStatus"
                if reading, !previous.busy || previous.operation != status.operation { reads += 1 }
                if (status.connectionActivity != nil) != (reading && clicked) { wrong += 1 }
            }
            session.send("read", operation: "fixture.read", interaction: .observation, announceSuccess: false)
            model.following.runtimeReadiness = .readyToRead
            if clicked { model.refreshFromHost() } else { model.refresh() }
            guard model.waitingConnectionActivity?.key == (clicked ? "host.refreshStatus" : nil),
                  model.hostActionsEnabled == !clicked, model.canRefreshFromHost == !clicked else {
                fail("\(what) did not show what waits")
            }
            guard waitUntil(waitBudget, { session.hasNothingPending && !model.following.signalled }) else {
                fail("\(what) did not settle")
            }
            session.removeStatusObserver(observer)
            guard reads == (clicked || connected ? 1 : 0), wrong == 0, model.waitingConnectionActivity == nil else {
                fail("\(what) was sent \(reads) times, with \(wrong) wrong readings")
            }
        }
    }
    // The real room-event handler may invalidate a just-announced scene while
    // a manual refresh awaits another request. Keep the player's read and send
    // it once that work ends: the next scene may never come, and until then
    // the player could not disconnect. The next scene still gets its own read.
    let previousTarget = services.targetObservation
    let target = TrainerTargetObservation(isRunning: true, launchGeneration: 1, processIdentifier: 42)
    services.targetObservation = target
    model.following.target = target
    model.following.runtimeReadiness = nil
    report(connected: true)
    guard let lifecycle = model.lifecycle else { fail("missing room lifecycle") }
    var reads: [TrainerTextToken?] = []
    let observer = session.observeStatus { previous, status in
        if status.busy, status.operation.key == "host.refreshStatus",
           !previous.busy || previous.operation != status.operation {
            reads.append(status.connectionActivity)
        }
    }
    // The queue drops a Refresh that it already holds with the scene. It is still owed, once.
    session.send("read", operation: "fixture.read", interaction: .observation, announceSuccess: false)
    model.refreshFromHost()
    guard model.waitingConnectionActivity == nil, session.currentStatus.connectionActivity != nil else {
        fail("a Refresh behind other work was not queued")
    }
    lifecycle.onEvent?(.roomTransitionStarted)
    guard waitUntil(waitBudget, { session.hasNothingPending && !model.following.hasQuestion && !model.following.asking }),
          reads == [.init(key: "host.refreshStatus")], model.waitingConnectionActivity == nil, model.hostActionsEnabled else {
        fail("a queued Refresh was lost or repeated with its scene: \(reads)")
    }
    reads = []
    report(connected: true)
    session.send("read", operation: "fixture.read", interaction: .observation, announceSuccess: false)
    lifecycle.onEvent?(.roomTransitionStarted)
    lifecycle.onEvent?(.roomLoaded)
    model.refreshFromHost()
    guard model.waitingConnectionActivity?.key == "host.refreshStatus" else { fail("a waiting Refresh was not shown") }
    lifecycle.onEvent?(.roomTransitionStarted)
    guard model.following.runtimeReadiness == .awaiting, !model.following.signalled,
          model.waitingConnectionActivity?.key == "host.refreshStatus",
          !model.hostActionsEnabled, !model.canRefreshFromHost else {
        fail("a same-process room transition dropped the player's pending Refresh")
    }
    guard waitUntil(waitBudget, { session.hasNothingPending && !model.following.hasQuestion }),
          reads == [.init(key: "host.refreshStatus")], model.waitingConnectionActivity == nil,
          model.hostActionsEnabled else {
        fail("a manual Refresh was lost, repeated or held the sidebar until the next room: \(reads)")
    }
    // This fixture's status has no report. A real one leaves the page between rooms.
    report(connected: true)
    lifecycle.onEvent?(.roomTransitionStarted)
    lifecycle.onEvent?(.roomLoaded)
    guard waitUntil(waitBudget, { session.hasNothingPending && !model.following.hasQuestion }),
          reads == [.init(key: "host.refreshStatus"), nil], model.waitingConnectionActivity == nil,
          services.targetObservation == target else {
        fail("the next room was not read once, or its read was shown as the player's")
    }
    session.removeStatusObserver(observer)

    // A retired Worker ends an unanswered question, unlike native scene changes.
    model.following.manualRefreshWaits = true
    model.backendDidStop()
    guard model.waitingConnectionActivity == nil else { fail("a retired Worker's Refresh still shows") }
    services.targetObservation = previousTarget
    model.following.target = previousTarget
    model.following.cancelQuestion()
    model.following.runtimeReadiness = nil
    report()

    // The live request ID must advance even if pre-entry authority did not.
    guard case .metrics(let cards, _, _) = model.workbench.sections[0].groups[2] else { fail("missing cards") }
    let partial: [String: Any] = ["workbench": ["connected": false, "controls": ["current": [:]]]]
    func observePartial() -> BackendReply {
        var reply = BackendReply(requestID: UUID().uuidString, command: "status",
            hostProtocolVersion: descriptor.expectedHostProtocolVersion, moduleProtocolVersion: descriptor.expectedModuleProtocolVersion,
            gameID: descriptor.id, operation: .init(key: "fixture.read"), announceSuccess: false, success: true,
            projectedResult: partial, projectedState: nil, deferredBody: nil, failure: nil,
            targetScope: .observation, hello: nil, save: nil, managementPayload: nil)
        reply.targetAccepted = true
        reply.admittedObservation = session.currentTargetObservationID
        guard model.applyDecodedBackendReply(reply), model.acceptsWorkbenchReceipt(reply) else { fail("receipt not accepted") }
        return reply
    }
    let initialReceipt = observePartial()
    let eligibility = trackInvalidation { _ = model.metricEditIssue(cards[0]) }
    let newerReceipt = observePartial()
    guard !eligibility(), !model.acceptsWorkbenchReceipt(initialReceipt) else {
        fail("a fresh equivalent receipt replaced the editor or revived an older request")
    }
    model.applyBackendPayload(partial)
    guard eligibility(), !model.acceptsWorkbenchReceipt(newerReceipt) else {
        fail("the editor retained permission from a retired receipt")
    }

    report(blocked: true)
    let queued = key.captureOwner()
    guard model.unavailableReason(row)?.key == "stub.disabled", queued() else { fail("disabled key lost refusal feedback") }
    var feedback: [TrainerHotkeyFeedback] = []
    model.performShortcut(key.actionID, play: { feedback.append($0) })
    guard feedback == [.rejected], session.hasNothingPending else { fail("refused key did not stop before dispatch") }
    report(blocked: false)
    let fresh = key.captureOwner()
    guard model.unavailableReason(row) == nil, !queued(), fresh() else {
        fail("key pressed during a refusal ran when the control recovered, or a fresh press stayed disabled")
    }

    // Only a cancellation that still belongs to the same control gets feedback.
    enum Refresh { case refusal, replacement, disconnect, observation, teardown, warning }
    for event in [Refresh.refusal, .replacement, .disconnect, .observation, .teardown, .warning] {
        report(owner: "same", connected: event == .disconnect)
        feedback.removeAll()
        services.feedback.clearNotice()
        let before = edits().count
        session.send("read", operation: "fixture.read", interaction: .observation, announceSuccess: false, reply: { _ in
            if event == .teardown { model.following.ending = true }
            if event == .observation { session.invalidateTargetObservation() }
            if event == .warning { services.feedback.present("stub.specific", tone: .warning) }
            report(blocked: true, owner: event == .replacement ? "other" : "same")
        })
        model.performShortcut(key.actionID, play: { feedback.append($0) })
        guard waitUntil(waitBudget, { session.hasNothingPending }), edits().count == before else {
            fail("refused shortcut reached the Worker")
        }
        model.following.ending = false
        let expected = event == .refusal ? "host.workbench.requestNotSent" : event == .warning ? "stub.specific" : nil
        guard services.feedback.notice?.text.key == expected, feedback == (expected == nil ? [] : [.rejected]) else {
            fail("incorrect shortcut cancellation feedback after \(event)")
        }
    }

    // A read can refuse a control or change its owner before a queued edit
    // starts. Count only what actually reached the fixture Worker.
    var completions: [Bool] = []
    func behindRead(_ id: String, edit: (UInt64) -> Void) {
        let cases: [(String?, String?, Bool)] = [
            ("first", "second", false), ("same", "same", true), ("same", "same", false),
            (nil, "first", false), (nil, nil, true), (nil, nil, false),
        ]
        for (owner, replacement, refused) in cases {
            report(owner: owner)
            let before = edits().count
            completions = []
            session.send("read", operation: "fixture.read", interaction: .observation, reply: { _ in
                report(owner: replacement, update: refused ? (id, ["issue": ["key": "stub.disabled"]]) : nil)
            })
            edit(model.controlGeneration(id))
            guard waitUntil(waitBudget, { session.hasNothingPending }) else { fail("queued edit did not settle") }
            let delivered = edits().dropFirst(before)
            let accepted = owner == replacement && !refused
            guard delivered.allSatisfy({ $0["item"] as? String == owner }),
                  delivered.count == (accepted ? (id == "enabled" ? 2 : 1) : 0) else {
                fail("queued \(id) edit ignored its owner or refusal: \(delivered)")
            }
            if id == "enabled" {
                guard completions == [accepted, accepted],
                      delivered.compactMap({ $0["value"] as? Bool }) == (accepted ? [true, false] : []) else {
                    fail("queued toggles lost their delivery order: \(delivered)")
                }
            }
        }
    }
    for row in model.workbench.rows {
        behindRead(row.id) { generation in
            switch row.kind {
            case .toggle:
                for _ in 0..<2 { model.toggle(row, generation: generation, completion: { completions.append($0) }) }
            case .action: model.perform(row, intent: model.actionIntent(row), generation: generation)
            case .select: model.select("B", in: row, generation: generation)
            case .percent, .speed: model.set(row, to: 1.1, generation: generation)
            }
        }
        if case .percent = row.kind { behindRead(row.id) { model.resetNative(row, generation: $0) } }
        if let factor = row.multiplier {
            behindRead(factor.id) { model.setMultiplier(factor, to: 1.3, title: row.title, generation: $0) }
        }
    }
    guard let select = model.workbench.rows.first(where: { $0.id == "subject" }) else { fail("missing select row") }
    // The control can keep its binding but lose the reading required for editing.
    func refreshed(_ id: String, to value: Any?, edit: (UInt64) -> Void) -> Int {
        report(owner: "same")
        let before = edits().count
        session.send("read", operation: "fixture.read", interaction: .observation, reply: { _ in
            if let value { report(owner: "same", update: (id, ["value": value])) }
            else { report(owner: "same", withoutReading: id) }
        })
        edit(model.controlGeneration(id))
        guard waitUntil(waitBudget, { session.hasNothingPending }) else { fail("missing-reading edit did not settle") }
        return edits().count - before
    }
    guard let speed = model.workbench.speed, let factor = row.multiplier,
          let rate = model.workbench.rows.first(where: { $0.id == "rate" }) else { fail("fixture controls missing") }
    let writes = [
        refreshed(row.id, to: nil) { model.toggle(row, generation: $0) },
        refreshed(row.id, to: 1) { model.toggle(row, generation: $0) },
        refreshed(speed.id, to: nil) { model.set(speed, to: 1.1, generation: $0) },
        refreshed(factor.id, to: nil) { model.setMultiplier(factor, to: 1.3, title: row.title, generation: $0) },
        refreshed(rate.id, to: nil) { model.set(rate, to: 1.1, generation: $0) },
        refreshed(rate.id, to: nil) { model.resetNative(rate, generation: $0) },
        refreshed(rate.id, to: NSNull()) { model.resetNative(rate, generation: $0) },
        refreshed(rate.id, to: NSNull()) { model.set(rate, to: 1.1, generation: $0) },
        refreshed(select.id, to: nil) { model.select("B", in: select, generation: $0) },
    ]
    guard writes == [0, 0, 0, 0, 0, 0, 0, 1, 1] else { fail("queued edits lost their readings: \(writes)") }

    // The visible reading stays authoritative, but reversing an admitted
    // numeric edit to that reading is a new intent rather than a no-op.
    do {
        report(owner: "same")
        let generation = model.controlGeneration(factor.id), before = edits().count
        session.send("read", operation: "fixture.read", interaction: .observation, announceSuccess: false)
        model.setMultiplier(factor, to: 1.5, title: row.title, generation: generation)
        guard model.newestNumeric(factor.id)?.number == 1.5, model.number(factor.id) == 1 else { fail("pending intent replaced live reading") }
        model.setMultiplier(factor, to: 1, title: row.title, generation: generation)
        guard waitUntil(waitBudget, { session.hasNothingPending }),
              edits().dropFirst(before).compactMap({ ($0["value"] as? NSNumber)?.doubleValue }) == [1.5, 1],
              model.newestNumeric(factor.id)?.number == 1 else { fail("reversal to acknowledged numeric value was lost") }
    }
    do {
        report(owner: "same")
        let generation = model.controlGeneration(factor.id), before = edits().count
        services.feedback.clearNotice()
        session.send("read", operation: "fixture.read", interaction: .observation, announceSuccess: false,
                     reply: { _ in report(owner: "same", update: (factor.id, ["issue": ["key": "stub.disabled"]])) })
        model.setMultiplier(factor, to: 1.5, title: row.title, generation: generation)
        guard waitUntil(waitBudget, { session.hasNothingPending }), edits().count == before,
              services.feedback.notice?.text.key == "host.workbench.requestNotSent" else { fail("same-owner numeric refusal lost its feedback") }
    }
    do {
        report(owner: "same", update: (rate.id, ["value": NSNull()]))
        let generation = model.controlGeneration(rate.id), before = edits().count
        let paired = rate.pairedAction!
        guard model.pairedIssue(paired) == nil else { fail("idle paired action unavailable") }
        session.send("read", operation: "fixture.read", interaction: .observation, announceSuccess: false)
        guard model.pairedIssue(paired) == .busy else { fail("paired action offered while dispatch is blocked") }
        model.set(rate, to: 1.5, generation: generation)
        model.resetNative(rate, generation: generation)
        guard waitUntil(waitBudget, { session.hasNothingPending }), model.pairedIssue(paired) == nil else { fail("paired admission did not recover") }
        let sent = Array(edits().dropFirst(before))
        guard sent.count == 2, (sent[0]["value"] as? NSNumber)?.doubleValue == 1.5, sent[1]["value"] is NSNull else { fail("native clear lost behind an earlier override") }
    }
    do {
        report(owner: "same")
        let generation = model.controlGeneration(factor.id), before = edits().count
        services.feedback.clearNotice()
        session.send("read", operation: "fixture.read", interaction: .observation, announceSuccess: false, reply: { _ in report(owner: "new") })
        model.setMultiplier(factor, to: 1.5, title: row.title, generation: generation)
        model.setMultiplier(factor, to: 1, title: row.title, generation: generation)
        guard waitUntil(waitBudget, { session.hasNothingPending }), edits().count == before,
              model.newestNumeric(factor.id)?.number == 1, services.feedback.notice == nil else { fail("queued numeric reversal followed a retired owner") }
    }

    func queuedSelection(_ choices: [[String: Any]], value: String = "A", refused: Bool = false,
                         owner: String? = "same", replacement: String? = "same", pick: String = "B",
                         initial: String = "A") -> Int {
        report(owner: owner, subject: ["value": initial, "choices": [["id": "A"], ["id": pick]]])
        let generation = model.controlGeneration(select.id)
        let before = edits().count
        var subject: [String: Any] = ["choices": choices, "value": value]
        if refused { subject["issue"] = ["key": "stub.disabled"] }
        session.send("read", operation: "fixture.read", interaction: .observation,
                     reply: { _ in report(owner: replacement, subject: subject) })
        model.select(pick, in: select, generation: generation)
        guard waitUntil(waitBudget, { session.hasNothingPending }),
              (owner == replacement) == (generation == model.controlGeneration(select.id)) else {
            fail("queued selection changed owner or did not settle")
        }
        let delivered = edits().dropFirst(before)
        guard delivered.allSatisfy({
            ($0["value"] as? String)?.utf8.elementsEqual(pick.utf8) == true && $0["item"] as? String == owner
        }) else { fail("wrong queued selection: \(delivered)") }
        return delivered.count
    }
    let a = ["id": "A"], b = ["id": "B"]
    let selections = [
        queuedSelection([b, a]), queuedSelection([a]), queuedSelection([a, ["id": "B", "enabled": false]]),
        queuedSelection([a, b], value: "B"), queuedSelection([a, b], refused: true),
        queuedSelection([a, b], owner: nil), queuedSelection([a, b], owner: nil, replacement: nil),
    ]
    guard selections == [1, 0, 0, 0, 0, 0, 1] else { fail("queued selection remained stale: \(selections)") }
    // Canonically equivalent replacements can be the only change in a report.
    let encoded = [a, ["id": decomposed]]
    let oldSelection = queuedSelection(encoded, pick: composed)
    let freshSelection = queuedSelection(encoded, pick: decomposed)
    // A canonically equivalent reading does not acknowledge the new wire ID.
    let afterRefresh = queuedSelection(encoded, value: composed, pick: decomposed)
    let fromStale = queuedSelection([a, ["id": composed]], value: decomposed, pick: composed, initial: decomposed)
    guard [afterRefresh, fromStale] == [1, 1] else { fail("wrong ID counted as selected: \(afterRefresh), \(fromStale)") }

    // A read can replace the pick or reverse the button without changing its
    // binding. A submitted explicit choice survives the normal draft reset.
    guard let pick = model.workbench.rows.first(where: { $0.id == "pick" }),
          let input = pick.inputs.first else { fail("missing action picker") }
    func encodedPick(draft: Bool, fresh: Bool, reading: String? = nil) -> Int {
        model.dropDrafts(of: pick.id)
        report(owner: "same", selected: draft ? "A" : composed, other: composed)
        if draft { model.choose(composed, for: input, in: pick, generation: model.inputGeneration(input, in: pick)) }
        let intent = model.actionIntent(pick), generation = model.controlGeneration(pick.id)
        guard intent.picks[input.id]?.utf8.elementsEqual(composed.utf8) == true else { fail("missing initial option") }
        report(owner: "same", selected: draft ? "A" : decomposed, other: decomposed,
               update: reading.map { ("choice", ["value": $0]) })
        if draft, model.actionIntent(pick).picks[input.id] != "A" { fail("retired draft claimed a new option") }
        if fresh { model.choose(decomposed, for: input, in: pick, generation: model.inputGeneration(input, in: pick)) }
        let before = edits().count
        model.perform(pick, intent: fresh ? model.actionIntent(pick) : intent, generation: generation)
        guard waitUntil(waitBudget, { session.hasNothingPending }) else { fail("encoded action did not settle") }
        let delivered = edits().dropFirst(before)
        if fresh, !delivered.allSatisfy({ ($0["picked"] as? String)?.utf8.elementsEqual(decomposed.utf8) == true }) {
            fail("fresh action sent a retired option ID")
        }
        return delivered.count
    }
    let identities = [oldSelection, freshSelection, encodedPick(draft: false, fresh: false),
                      encodedPick(draft: true, fresh: false), encodedPick(draft: true, fresh: true),
                      encodedPick(draft: true, fresh: true, reading: composed),
                      encodedPick(draft: true, fresh: true, reading: decomposed)]
    guard identities == [0, 1, 0, 0, 1, 1, 0] else { fail("stale wire selection: \(identities)") }

    func queuedPick(draft: Bool = false, fallback: Bool = false, refresh: @escaping () -> Void) -> [String] {
        report(owner: "same", fallback: fallback)
        let generation = model.controlGeneration(pick.id)
        if draft { model.choose("B", for: input, in: pick, generation: model.inputGeneration(input, in: pick)) }
        let intent = model.actionIntent(pick)
        guard intent.picks[input.id] == (draft ? "B" : "A"), intent.latched == fallback else { fail("missing original intent") }
        let before = edits().count
        services.feedback.clearNotice()
        session.send("read", operation: "fixture.read", interaction: .observation, announceSuccess: false, reply: { _ in refresh() })
        var done = [Bool]()
        model.perform(pick, intent: intent, generation: generation, completion: { done.append($0) })
        guard waitUntil(waitBudget, { session.hasNothingPending }), generation == model.controlGeneration(pick.id) else {
            fail("same-owner action changed generation or did not settle")
        }
        let delivered = edits().dropFirst(before)
        guard done == [!delivered.isEmpty] else { fail("wrong queued action receipt: \(done)") }
        guard (services.feedback.notice?.text.key == "host.workbench.requestNotSent") == delivered.isEmpty else {
            fail("wrong queued action cancellation notice")
        }
        return delivered.compactMap { $0["picked"] as? String }
    }
    let picks = [
        queuedPick { report(owner: "same") },
        queuedPick { report(owner: "same", selected: "B") },
        queuedPick { report(owner: "same", selected: nil) },
        queuedPick { report(owner: "same", latched: true) },
        queuedPick { report(owner: "same", refused: true) },
        queuedPick(draft: true) { report(owner: "same") },
        queuedPick(draft: true) { report(owner: "same", includeB: false) },
        queuedPick(fallback: true) { report(owner: "same", fallback: true) },
        queuedPick {
            model.choose("B", for: input, in: pick, generation: model.inputGeneration(input, in: pick))
            report(owner: "same")
        },
    ]
    guard picks == [["A"], [], [], [], [], ["B"], [], ["A"], ["A"]], model.actionIntent(pick).picks[input.id] == "B" else {
        fail("queued pick outlived its action or replaced a new draft: \(picks)")
    }

    try checkQueuedVariants(session, commands: commands, services: services, edits: edits)
    try checkQueuedSubjects(session, commands: commands, services: services, edits: edits)
    try checkSubjectApprovals(session, commands: commands, services: services, edits: edits)
    try checkEditorQuestion(session, commands: commands, services: services, edits: edits)
    try checkEditorReviews(session, commands: commands, services: services, edits: edits)
    try checkQueuedResources(session, commands: commands, services: services, edits: edits)
    try checkResourceRefreshes(session, commands: commands, services: services)

    model.dropDrafts(of: pick.id)
    report(owner: "same", other: composed)
    let menu = model.inputGeneration(input, in: pick)
    model.choose(composed, for: input, in: pick, generation: menu)
    report(owner: "same", other: decomposed)
    report(owner: "same", other: composed)
    model.choose(composed, for: input, in: pick, generation: menu)
    guard model.actionIntent(pick).picks[input.id] == "A" else { fail("retired draft or menu selection returned") }
    model.choose(composed, for: input, in: pick, generation: model.inputGeneration(input, in: pick))
    guard model.actionIntent(pick).picks[input.id] == composed else { fail("the fresh menu could not pick a returned option") }

    guard case .metrics(let metrics, _, _) = model.workbench.sections[0].groups.last else { fail("missing fixture metrics") }
    func limited(_ id: String, to fields: [String: Any], value: Double, edit: (UInt64) -> Void) -> Int {
        report(owner: "same")
        let generation = model.controlGeneration(id), before = edits().count
        session.send("read", operation: "fixture.read", interaction: .observation,
                     reply: { _ in report(owner: "same", update: (id, fields)) })
        edit(generation)
        guard waitUntil(waitBudget, { session.hasNothingPending }), generation == model.controlGeneration(id) else {
            fail("metric bounds changed the owner of \(id)")
        }
        let delivered = edits().dropFirst(before)
        guard delivered.allSatisfy({ ($0["value"] as? NSNumber)?.doubleValue == value && $0["item"] as? String == "same" })
        else { fail("wrong queued metric payload for \(id)") }
        return delivered.count
    }
    func checkBounds(_ id: String, _ value: Int, edit: (UInt64) -> Void) {
        let reports: [[String: Any]] = [
            ["ceiling": value], ["ceiling": value - 1], ["minimum": value + 1],
            ["capacity": value - 1], ["issue": ["key": "stub.disabled"]], ["capacity": value],
        ]
        let counts = reports.map { limited(id, to: $0, value: Double(value), edit: edit) }
        guard counts == [1, 0, 0, 0, 0, 1] else { fail("stale \(id) edits: \(counts)") }
    }
    for metric in metrics {
        behindRead(metric.id) { model.set(metric, to: metric.style == .vital ? 14 : 1.1, generation: $0) }
        if let maximum = metric.maximumEdit {
            behindRead(maximum.id) { model.set(maximum, to: 42, title: metric.title, generation: $0) }
            checkBounds(metric.id, 14) { model.set(metric, to: 14, generation: $0) }
            checkBounds(maximum.id, 42) { model.set(maximum, to: 42, title: metric.title, generation: $0) }
        }
        if let relative = metric.relative {
            behindRead(relative.clear.id) { model.clear(relative, title: metric.title, generation: $0) }
            let counts = [1.1, 1.2].map { floor in
                limited(metric.id, to: ["minimum": floor], value: 1.1) { model.set(metric, to: 1.1, generation: $0) }
            }
            guard counts == [1, 0] else { fail("stale percentage edits: \(counts)") }
        }
    }

    // The fixture only echoes parameters. Simulate the Host's pending
    // launch and observed target transitions without opening an application.
    guard let entry = model.workbench.management?.maintenance.first else { fail("missing maintenance action") }
    func observe(_ running: Bool) {
        let generation = services.targetObservation.launchGeneration + (running ? 1 : 0)
        let target = TrainerTargetObservation(isRunning: running, launchGeneration: generation)
        services.targetObservation = target
        model.hostTargetLifetimeChanged(observation: target)
        session.invalidateTargetObservation()
    }
    func approvedDuringRead(_ change: @escaping () -> Void) -> Int {
        report()
        let before = edits().count
        session.send("read", operation: "fixture.read", interaction: .observation, reply: { _ in change() })
        model.ask(entry, generation: model.controlGeneration(entry.id))
        guard let review = model.management.confirming else { fail("maintenance review did not open") }
        model.answerMaintenance(review.id, approved: true)
        guard waitUntil(waitBudget, { session.hasNothingPending }) else { fail("maintenance did not settle") }
        return edits().count - before
    }
    let unchanged = approvedDuringRead {}
    let launching = approvedDuringRead { precondition(services.launch.begin()) }
    services.launch.finish(success: false)
    let running = approvedDuringRead { observe(true) }
    observe(false)
    let replaced = approvedDuringRead { observe(true); observe(false) }
    let reapproved = approvedDuringRead {}
    let deliveries = [unchanged, launching, running, replaced, reapproved]
    guard deliveries == [1, 0, 0, 0, 1] else { fail("queued maintenance outlived its review: \(deliveries)") }
    // A refusal belongs to one control. Clearing that metric and the
    // independently declared session cleanup requests remain available.
    guard let relative = metrics.last?.relative else { fail("missing relative metric") }
    report(owner: "same")
    let before = edits().count
    session.send("read", operation: "fixture.read", interaction: .observation, reply: { _ in
        report(owner: "same", update: ("relative", ["issue": ["key": "stub.disabled"]]))
    })
    model.clear(relative, title: "stub.clear", generation: model.controlGeneration(relative.clear.id))
    guard waitUntil(waitBudget, { session.hasNothingPending }), edits().count == before + 1 else {
        fail("a refused metric prevented its separate clear")
    }
    report(blocked: true, connected: true)
    model.disableAll()
    guard waitUntil(waitBudget, { session.hasNothingPending }), edits().last?["session"] as? String == "disable" else {
        fail("a refused toggle prevented disable all")
    }
    model.disconnectFromHost()
    guard waitUntil(waitBudget, { session.hasNothingPending }), edits().last?["session"] as? String == "disconnect" else {
        fail("a refused toggle prevented disconnect")
    }
}

@MainActor
private func checkQueuedSubjects(_ session: TrainerBackendSession, commands: TrainerCommandAdmissionTable,
                                 services: TrainerModuleServices, edits: () -> [[String: Any]]) throws {
    // Two separate menus can each contain one spelling of the same visible name.
    let declaration = #"""
    {"workbenchVersion":1,"session":{"refresh":{"command":"status"}},
     "sections":[{"id":"values","title":"stub.values","icon":"chart","groups":[{"kind":"editor","editor":{
       "id":"options","title":"stub.options","icon":"gift",
       "inputs":[{"kind":"choice","id":"family","title":"stub.family","param":"family"},
                 {"kind":"choice","id":"grade","title":"stub.grade","param":"grade","dependsOn":"family"},
                 {"kind":"number","id":"level","title":"stub.level","param":"level","dependsOn":"grade",
                  "count":{"minimum":1,"maximum":10}}],
       "actions":[{"id":"apply","button":"stub.apply","action":{"command":"fixture_edit"},
                   "inputIDs":["family","grade","level"],"subject":"grade"}],
       "layout":{"rows":[["family","grade","level","apply"]]}
     }},{"kind":"management"}]}]}
    """#
    let workbench = try GamePackWorkbench.validated(Data(declaration.utf8), commands: ["status", "fixture_edit"], prefix: "stub.",
        texts: ["stub.values", "stub.options", "stub.family", "stub.grade", "stub.level", "stub.apply"])
    let row = workbench.rows[0], first = "café", second = "cafe\u{301}"
    enum Update: CaseIterable { case same, label, allowed, hidden, variant }
    // Exercise both spellings as live IDs, with and without a separate
    // count change that would already cause the Host to accept a new state.
    for (current, other, count) in [(first, second, 1), (second, first, 2)] {
        let model = TrainerPackModel(workbench: workbench, commands: commands, services: services)
        func report(_ change: Update, count: Int) {
            let name = change == .label ? other : current
            let item: [String: Any] = ["id": current, "names": ["en": name, "zh-CN": name]]
            let a: [String: Any] = ["selected": current, "choices": [item]]
            let b: [String: Any] = ["selected": other, "choices": [["id": other, "count": count]]]
            let owner = change == .variant ? other : current
            let hidden = change == .hidden ? current : other
            let controls: [String: Any] = [
                "family": ["selected": "A", "choices": [["id": "A"], ["id": "B"]]],
                "grade": ["variants": ["A": a, "B": b]],
                "level": ["variants": [owner: ["value": 2]]],
                "apply": ["binding": ["owner": "same"], "allowedSubjects": [change == .allowed ? other : current],
                          "subjectActions": [hidden: ["hidden": true]]],
            ]
            model.applyBackendPayload(["workbench": ["connected": false, "controls": controls]])
            guard model.state != nil else { fail("invalid nested subject report") }
        }
        for update in Update.allCases {
            report(.same, count: 1)
            let intent = model.actionIntent(row), generation = model.controlGeneration(row.id), before = edits().count
            guard model.unavailableReason(row) == nil else { fail("fresh nested subject was refused") }
            session.send("read", operation: "fixture.read", interaction: .observation, reply: { _ in report(update, count: count) })
            model.perform(row, intent: intent, generation: generation, keepingInputs: true)
            guard waitUntil(waitBudget, { session.hasNothingPending }) else { fail("nested subject did not settle") }
            let valid = update == .same || update == .label, delivered = edits().dropFirst(before)
            guard delivered.count == (valid ? 1 : 0), (model.unavailableReason(row) == nil) == valid,
                  delivered.allSatisfy({
                      $0["family"] as? String == "A" && ($0["grade"] as? String)?.utf8.elementsEqual(current.utf8) == true
                          && $0["level"] as? Int == 2 && $0["owner"] as? String == "same"
                  }) else {
                fail("incorrect nested subject after \(update) with unrelated count \(count)")
            }
        }
    }
    typealias Control = WorkbenchState.Control
    let order = Control(choiceOrder: [first, "other"])
    let display = Control(subjectActions: [first: .init(buttonNames: ["en": first, "zh-CN": "B"])])
    guard order == order, order == Control(choiceOrder: [first, "other"]), order != Control(choiceOrder: [first]),
          order != Control(choiceOrder: ["other", first]), order != Control(choiceOrder: [second, "other"]),
          display == Control(subjectActions: [first: .init(buttonNames: ["en": second, "zh-CN": "B"])]),
          Control(allowedSubjects: []) != Control(), Control(subjectActions: [:]) != Control(),
          Control(choiceOrder: []) != Control(), Control(variants: [:]) != Control() else {
        fail("lost the order, spelling or presence of opaque action IDs")
    }
}

@MainActor
private func checkSubjectApprovals(_ session: TrainerBackendSession, commands: TrainerCommandAdmissionTable,
                                   services: TrainerModuleServices, edits: () -> [[String: Any]]) throws {
    let declaration = #"""
    {"workbenchVersion":1,"session":{"refresh":{"command":"status"}},
     "sections":[{"id":"values","title":"stub.values","icon":"chart","groups":[{"kind":"rows","rows":[
       {"kind":"action","id":"remove","title":"stub.item","icon":"gift","button":"stub.remove",
        "destructive":true,"confirmation":{"title":"stub.item","message":"stub.review"},
        "action":{"command":"fixture_edit"}}
     ]},{"kind":"management"}]}]}
    """#
    let workbench = try GamePackWorkbench.validated(Data(declaration.utf8), commands: ["status", "fixture_edit"], prefix: "stub.",
        texts: ["stub.values", "stub.item", "stub.remove", "stub.review"])
    let model = TrainerPackModel(workbench: workbench, commands: commands, services: services)
    let row = workbench.rows[0], first = "café", second = "cafe\u{301}"
    func report(_ id: String, name: String) {
        let subject: [String: Any] = ["id": id, "names": ["en": name, "zh-CN": name]]
        let control: [String: Any] = ["binding": ["owner": "same"], "subject": subject]
        model.applyBackendPayload(["workbench": ["connected": false, "controls": [row.id: control]]])
        guard model.state?.controls[row.id]?.subject?.id.utf8.elementsEqual(id.utf8) == true else {
            fail("wrong displayed subject")
        }
    }
    // Refresh either while the question is open or after approval but
    // before the queued request reaches the Worker.
    func approve(_ from: String, _ to: String, queued: Bool = false, roundTrip: Bool = false) -> Int {
        report(from, name: first)
        let before = edits().count
        model.askAction(row, intent: model.actionIntent(row), generation: model.controlGeneration(row.id))
        guard let asked = model.actionQuestion else { fail("missing subject confirmation") }
        func refresh() {
            report(to, name: second)
            if roundTrip { report(from, name: first) }
        }
        if queued { session.send("read", operation: "fixture.read", interaction: .observation, reply: { _ in refresh() }) }
        else { refresh() }
        let open = model.actionQuestion?.id == asked.id
        model.answerActionQuestion(asked.id, approved: true)
        guard waitUntil(waitBudget, { session.hasNothingPending }), model.actionQuestion == nil else {
            fail("subject confirmation did not settle")
        }
        let sent = edits().count - before
        guard queued || open == (sent == 1) else { fail("question outlived its subject") }
        return sent
    }
    let sent = [approve(first, first), approve(first, second), approve(second, first, roundTrip: true),
                approve(first, "other"), approve(first, second, queued: true), approve(second, second, queued: true)]
    guard sent == [1, 0, 0, 0, 0, 1] else { fail("approval followed a replacement subject: \(sent)") }
}

/// An editor action that cannot be undone asks first, and then sends what was chosen once.
@MainActor
private func checkEditorQuestion(_ session: TrainerBackendSession, commands: TrainerCommandAdmissionTable,
                                 services: TrainerModuleServices, edits: () -> [[String: Any]]) throws {
    let declaration = #"""
    {"workbenchVersion":1,"session":{"refresh":{"command":"status"}},
     "sections":[{"id":"values","title":"stub.values","icon":"chart","groups":[{"kind":"editor","editor":{
       "id":"eggs","title":"stub.item","icon":"gift",
       "inputs":[{"kind":"choice","id":"owner","title":"stub.item","param":"character"}],
       "actions":[{"id":"clear","button":"stub.remove","action":{"command":"fixture_edit"},"inputIDs":["owner"],"subject":"owner",
                   "destructive":true,"confirmation":{"title":"stub.remove","message":"stub.review"}}],
       "layout":{"rows":[["owner","clear"]]}
     }},{"kind":"management"}]}]}
    """#
    let workbench = try GamePackWorkbench.validated(Data(declaration.utf8), commands: ["status", "fixture_edit"], prefix: "stub.",
        texts: ["stub.values", "stub.item", "stub.remove", "stub.review"])
    guard workbench.requiredCoreCapabilities.contains("editor_confirmation_v1") else { fail("an older App would drop the question") }
    let model = TrainerPackModel(workbench: workbench, commands: commands, services: services), row = workbench.rows[0]
    let choices: [[String: Any]] = [["id": "A"], ["id": "B"]]
    model.applyBackendPayload(["workbench": ["connected": false, "controls": [
        "owner": ["selected": "A", "choices": choices],
        "clear": ["binding": ["owner": "same"], "allowedSubjects": ["A", "B"]],
    ]]])
    let before = edits().count, intent = model.actionIntent(row), generation = model.controlGeneration(row.id)
    func answer(_ approved: Bool) -> [[String: Any]] {
        model.askAction(row, intent: intent, generation: generation, keepingInputs: true)
        guard let asked = model.actionQuestion(for: row) else { fail("an editor action did not ask") }
        model.answerActionQuestion(asked.id, approved: approved)
        guard waitUntil(waitBudget, { session.hasNothingPending }), model.actionQuestion == nil else { fail("the answer did not settle") }
        return Array(edits().dropFirst(before))
    }
    model.perform(row, intent: intent, generation: generation, keepingInputs: true)
    guard waitUntil(waitBudget, { session.hasNothingPending }), edits().count == before, answer(false).isEmpty else {
        fail("an editor action ran without the player's answer")
    }
    let sent = answer(true)
    guard sent.count == 1, sent[0]["character"] as? String == "A" else { fail("the answer sent \(sent)") }
}

@MainActor
private func checkQueuedResources(_ session: TrainerBackendSession, commands: TrainerCommandAdmissionTable,
                                  services: TrainerModuleServices, edits: () -> [[String: Any]]) throws {
    let declaration = #"""
    {"workbenchVersion":1,"session":{"refresh":{"command":"status"}},
     "sections":[{"id":"counts","title":"stub.values","icon":"chart","groups":[
       {"kind":"resourceEditor","editor":{"id":"materials","title":"stub.materials","icon":"gift",
        "count":{"minimum":1,"maximum":999},"action":{"command":"fixture_edit","valueParam":"value"},
        "lock":{"command":"fixture_edit","valueParam":"locked"},"refresh":{"command":"read"},"preferReported":true}}
     ]}]}
    """#
    let workbench = try JSONDecoder().decode(GamePackWorkbench.self, from: Data(declaration.utf8))
    let editor = workbench.resourceEditors[0]
    let original = "café", alias = "cafe\u{301}"
    enum Change: CaseIterable {
        case counts, label, sibling, versionOnly, item, reading, cachedReading, parameter, address
        case version, versionOnlyAlias, emptyVersion, missingVersion
        case reordered, owner, missingItem, fractional, collision
    }
    for change in Change.allCases {
        let model = TrainerPackModel(workbench: workbench, commands: commands, services: services)
        func report(_ update: Change?, connected: Bool = false, locked: Bool = false, active: Bool? = nil) {
            // A new owner may reuse a version token with a different order
            // and a byte-distinct address for the very same item.
            let reordered = update == .reordered || update == .owner
            if update == .owner { model.retireResourceCatalogAuthority() }
            let label = update == .label ? alias : original
            let names = ["en": label, "zh-CN": label]
            let item = update == .item ? alias : original
            let key = update == .parameter ? alias : original
            let entry: [String: Any] = ["id": item, "group": "group", "names": names,
                                        "params": [key: update == .address || reordered ? alias : original]]
            let reading = update == .reading || update == .cachedReading ? alias : item
            var values: [String: Any] = ["value": update == .counts ? 12 : 11, "locked": locked]
            if let active { values["active"] = active }
            if update == .fractional { values["value"] = 11.5 }
            if update == .collision { values["binding"] = [key: "occupied"] }
            var readings = [reading: values]
            if update == .missingItem { readings.removeValue(forKey: reading) }
            if update != .versionOnly { readings["other"] = ["value": 5, "locked": update == .sibling] }
            var resource: [String: Any] = ["items": readings, "catalogVersion": original]
            if update == .version || update == .versionOnlyAlias || update == .reordered { resource["catalogVersion"] = alias }
            if update == .emptyVersion { resource["catalogVersion"] = "" }
            if update == .missingVersion { resource["catalogVersion"] = nil }
            if update != .versionOnly && update != .versionOnlyAlias && update != .cachedReading {
                let other: [String: Any] = ["id": "other", "group": "group", "names": names, "params": [original: "other"]]
                resource["catalog"] = ["items": reordered ? [other, entry] : [entry, other],
                                       "groups": [["id": "group", "names": names] as [String: Any]]]
            }
            model.applyBackendPayload(["workbench": ["connected": connected, "controls": [editor.id: ["resource": resource]]]])
        }
        report(nil)
        if change == .counts {
            report(nil, connected: true, locked: true)
            guard model.resourceLockPresentation(editor, item: original).phase == .mismatch else {
                fail("legacy resource lock without active proof presented as effective")
            }
            report(nil, connected: true, locked: true, active: false)
            guard model.resourceLockPresentation(editor, item: original).phase == .mismatch else {
                fail("resource lock mismatch lost its pending presentation")
            }
            report(nil, connected: true, locked: true, active: true)
            guard model.resourceLockPresentation(editor, item: original).phase == .active else {
                fail("proven current resource lock did not present as active")
            }
            report(nil)
            let started = edits().count, generation = model.resourceGeneration(editor, item: original)
            session.send("read", operation: "fixture.read", interaction: .observation, announceSuccess: false)
            model.setResource(editor, item: original, to: 23, generation: generation)
            model.setResource(editor, item: original, to: 11, generation: generation)
            guard waitUntil(waitBudget, { session.hasNothingPending }),
                  edits().dropFirst(started).compactMap({ ($0["value"] as? NSNumber)?.intValue }) == [23, 11] else {
                fail("resource reversal to the acknowledged amount was lost")
            }
        }
        // What the panel reads while it shows the other item.
        func trackPanel() -> () -> Bool {
            trackInvalidation {
                _ = [original, "other"].map { model.hasAmount($0, in: editor) }
                _ = (model.resourceCatalog(editor), model.resourceReading(editor, item: "other"),
                     model.resourceGeneration(editor, item: "other"), model.resourceLockGeneration(editor, item: "other"),
                     model.resourceIssue(editor, item: "other"), model.resourceLockPresentation(editor, item: "other"))
            }
        }
        if change == .counts || change == .missingItem {
            let panelChanged = trackPanel(), amountChanged = trackInvalidation { _ = model.resourceReading(editor, item: original) }
            report(change)
            guard amountChanged(), panelChanged() == (change == .missingItem) else {
                fail("a resource panel followed another item's amount, or missed that it was lost")
            }
            report(nil)
        }
        let before = edits().count
        let generation = model.resourceGeneration(editor, item: original)
        guard model.resourceIssue(editor, item: original) == nil,
              model.resourceIssue(editor, item: "other") == nil else { fail("missing initial resource") }
        // A reader can ask about the old directory while a replacement
        // report invalidates its generation, before the new catalog is set.
        let observed = DispatchSemaphore(value: 0)
        if change == .reordered {
            withObservationTracking {
                _ = model.resourceGeneration(editor, item: original)
            } onChange: {
                MainActor.assumeIsolated {
                    _ = model.resourceIssue(editor, item: "other")
                    observed.signal()
                }
            }
        }
        session.send("read", operation: "fixture.read", interaction: .observation, reply: { _ in report(change) })
        if change == .parameter || change == .label || change == .sibling {
            model.toggleResourceLock(editor, item: original, locked: false,
                                     generation: model.resourceLockGeneration(editor, item: original))
        } else {
            model.setResource(editor, item: original, to: 23, generation: model.resourceGeneration(editor, item: original))
        }
        let retained = change == .counts || change == .label || change == .sibling || change == .versionOnly
        let replaced = change == .version || change == .reordered || change == .owner
        guard waitUntil(waitBudget, { session.hasNothingPending }), edits().count == before + (retained ? 1 : 0),
              (model.resourceIssue(editor, item: original) == nil) == (retained || replaced) else {
            fail("resource edit or current readiness after \(change)")
        }
        if change == .missingItem || change == .fractional || change == .collision {
            let expected: TrainerTextToken = change == .missingItem ? .notReported
                : change == .fractional ? .precision : .init(key: "host.workbench.unreadable")
            guard model.resourceIssue(editor, item: original) == expected,
                  model.resourceIssue(editor, item: "other") == nil,
                  model.resourcePanelIssue(editor) == nil else { fail("a resource refusal leaked to its sibling after \(change)") }
        }
        if replaced {
            if change == .reordered && observed.wait(timeout: .now()) != .success { fail("missed catalog invalidation") }
            let current = model.resourceGeneration(editor, item: original)
            model.setResource(editor, item: original, to: 22, generation: generation)
            for rejected in [0, 24.5, 1000] {
                model.setResource(editor, item: original, to: rejected, generation: current)
            }
            model.setResource(editor, item: original, to: 24, generation: current)
            guard waitUntil(waitBudget, { session.hasNothingPending }), edits().count == before + 1,
                  edits().last?["value"] as? Int == 24,
                  let address = edits().last?[original] as? String,
                  address.utf8.elementsEqual((change == .version ? original : alias).utf8) else {
                fail("resource edit used a stale generation, amount or address after \(change)")
            }
        }
    }
}

/// A catalogue that only the running game can supply is read once it is connected.
/// Before that its Worker could only refuse, and the sidebar would show the refusal.
@MainActor
private func checkResourceRefreshes(_ session: TrainerBackendSession, commands: TrainerCommandAdmissionTable,
                                    services: TrainerModuleServices) throws {
    // "status" needs the running game here, and "read" does not.
    for (command, reads) in [("status", [false, true]), ("read", [true, true])] {
        let declaration = #"""
        {"workbenchVersion":1,"session":{"refresh":{"command":"status"}},
         "sections":[{"id":"counts","title":"stub.values","icon":"chart","groups":[
           {"kind":"resourceEditor","editor":{"id":"materials","title":"stub.materials","icon":"gift",
            "count":{"minimum":1,"maximum":999},"action":{"command":"fixture_edit","valueParam":"value"},
            "refresh":{"command":"\#(command)"}}}
         ]}]}
        """#
        let model = TrainerPackModel(workbench: try JSONDecoder().decode(GamePackWorkbench.self, from: Data(declaration.utf8)),
                                     commands: commands, services: services)
        var started = 0
        let observer = session.observeStatus { previous, current in
            if current.busy, current.operation.key == "stub.materials", previous.operation.key != "stub.materials" { started += 1 }
        }
        defer { session.removeStatusObserver(observer) }
        for (connected, expected) in zip([false, true], reads) {
            var arrived = false
            started = 0
            // The version is known before its catalogue.
            let report: [String: Any] = ["workbench": ["connected": connected,
                "controls": ["materials": ["resource": ["items": [String: Any](), "catalogVersion": "one"]]]]]
            session.send("fixture_edit", params: ["receipt": ["ok": true, "result": report, "targetScope": ["kind": "independent"]]],
                         operation: "fixture.report", announceSuccess: false, reply: { reply in
                _ = model.applyDecodedBackendReply(reply)
                model.applyBackendPayload(report)
                // The stub answers the follow-up without a state.
                arrived = model.state?.connected == connected
            })
            guard waitUntil(waitBudget, { arrived }) else {
                fail("the \(command) catalogue report did not arrive")
            }
            // The follow-up is scheduled behind the reply.
            _ = waitUntil(expected ? waitBudget : 0.1) { started > 0 }
            guard waitUntil(waitBudget, { session.hasNothingPending }), started == (expected ? 1 : 0) else {
                fail("\(command) read the catalogue \(started) times while connected=\(connected)")
            }
        }
    }
}

@MainActor
private func checkQueuedVariants(_ session: TrainerBackendSession, commands: TrainerCommandAdmissionTable,
                                 services: TrainerModuleServices, edits: () -> [[String: Any]]) throws {
    let declaration = #"""
    {"workbenchVersion":1,"session":{"refresh":{"command":"status"}},
     "sections":[{"id":"values","title":"stub.values","icon":"chart","groups":[{"kind":"editor","editor":{
       "id":"options","title":"stub.options","icon":"gift",
       "inputs":[{"kind":"choice","id":"family","title":"stub.family","param":"family"},
                 {"kind":"choice","id":"grade","title":"stub.grade","param":"grade","dependsOn":"family"},
                 {"kind":"number","id":"level","title":"stub.level","param":"level","dependsOn":"family",
                  "optional":true,"count":{"minimum":1,"maximum":10}}],
       "actions":[{"id":"apply","button":"stub.apply","action":{"command":"fixture_edit"},
                   "inputIDs":["family","grade","level"],"subject":"family"}],
       "layout":{"rows":[["family","grade","level","apply"]]}
     }}]}]}
    """#
    let model = TrainerPackModel(workbench: try JSONDecoder().decode(GamePackWorkbench.self, from: Data(declaration.utf8)),
        commands: commands, services: services)
    let row = model.workbench.rows[0], grade = row.inputs[1]
    func report(_ options: [[String: Any]], frozen: String? = nil, level: [String: Any] = ["value": 2]) {
        var variant: [String: Any] = ["choices": options]
        if let frozen { variant["inputEnabled"] = false; variant["value"] = frozen }
        let controls: [String: Any] = [
            "family": ["selected": "fruit", "choices": [["id": "fruit"]]],
            "grade": ["variants": ["fruit": variant]],
            "level": ["variants": ["fruit": level]],
            "apply": ["binding": ["owner": "same"], "allowedSubjects": ["fruit"]],
        ]
        model.applyBackendPayload(["workbench": ["connected": false, "controls": controls]])
        guard model.state != nil else { fail("invalid scoped choice report") }
    }
    let a = ["id": "A"], b = ["id": "B"]
    let suggestedA: [String: Any] = ["id": "A", "selected": true]
    let suggestedB: [String: Any] = ["id": "B", "selected": true]
    let forcedA: [String: Any] = ["id": "A", "inputEnabled": false]
    let forcedB: [String: Any] = ["id": "B", "inputEnabled": false]
    func check(_ expected: String?, _ options: [[String: Any]], frozen: String? = nil, draft: Bool = false) {
        model.dropDrafts(of: row.id)
        report(draft ? [a, suggestedB] : [suggestedA, b])
        if draft { model.choose("A", for: grade, in: row, generation: model.inputGeneration(grade, in: row)) }
        let intent = model.actionIntent(row), generation = model.controlGeneration(row.id)
        guard intent.picks["grade"] == "A", model.unavailableReason(row) == nil else { fail("missing initial grade") }
        let before = edits().count
        session.send("read", operation: "fixture.read", interaction: .observation, reply: { _ in report(options, frozen: frozen) })
        // Keep the submitted form on screen so its refreshed choice can be compared to delivery.
        model.perform(row, intent: intent, generation: generation, keepingInputs: true)
        guard waitUntil(waitBudget, { session.hasNothingPending }), model.controlGeneration(row.id) == generation else {
            fail("variant changed its owner")
        }
        let delivered = edits().dropFirst(before)
        let displayed = model.actionIntent(row).picks[grade.id]
        guard displayed == expected, delivered.count == (expected == "A" ? 1 : 0),
              delivered.allSatisfy({ $0["grade"] as? String == "A" }) else {
            fail("expected grade \(String(describing: expected)), displayed \(String(describing: displayed)), sent \(delivered)")
        }
    }
    check("A", [suggestedA, b])
    check("B", [a, suggestedB])
    check(nil, [suggestedA, suggestedB])
    check(nil, [["id": "A", "selected": true, "enabled": false], b])
    check("A", [a, suggestedB], draft: true)
    check("B", [suggestedA, forcedB])
    check("B", [a, forcedB], draft: true)
    check(nil, [forcedA, forcedB], draft: true)
    check("A", [forcedA, b], draft: true)
    check("B", [a, b], frozen: "B")
    check("A", [a, b], frozen: "A")

    // A pending action owns the value that was typed, even after its draft
    // clears. The refreshed floor, ceiling and frozen reading still apply.
    let level = row.inputs[2]
    let open = ["value": 2, "minimum": 1, "ceiling": 8]
    let fixed: [String: Any] = ["value": 2, "inputEnabled": false]
    func queuedLevel(_ next: [String: Any], from previous: [String: Any]? = nil, draft: String? = nil,
                     editing: String? = nil) -> [Int] {
        model.dropDrafts(of: row.id)
        report([suggestedA, b], level: previous ?? open)
        func type(_ text: String) {
            model.type(text, for: level, in: row, generation: model.inputGeneration(level, in: row))
            guard model.value(of: level, in: row)?.numberText == text else { fail("missing level draft") }
        }
        if let draft { type(draft) }
        let generation = model.controlGeneration(row.id), before = edits().count
        guard model.unavailableReason(row) == nil else { fail("level unavailable before refresh") }
        session.send("read", operation: "fixture.read", interaction: .observation, reply: { _ in
            report([suggestedA, b], level: next)
            if let editing { type(editing) }
        })
        model.perform(row, intent: model.actionIntent(row), generation: generation)
        guard waitUntil(waitBudget, { session.hasNothingPending }), model.controlGeneration(row.id) == generation else {
            fail("queued level lost its owner")
        }
        if let editing, model.value(of: level, in: row)?.numberText != editing { fail("queued action consumed a later draft") }
        return edits().dropFirst(before).map {
            guard let level = $0["level"] as? Int else { fail("missing submitted level") }
            return level
        }
    }
    let levels = [
        queuedLevel(open, draft: "6"), queuedLevel(["value": 7, "minimum": 7], draft: "6"),
        queuedLevel(["value": 2, "ceiling": 5], draft: "6"),
        queuedLevel(["value": 4, "ceiling": 6], draft: "6", editing: "3"),
        queuedLevel(["value": 4]), queuedLevel(fixed, from: fixed),
        queuedLevel(["value": 3, "inputEnabled": false], from: fixed), queuedLevel(fixed, draft: "6"),
        queuedLevel(["value": 6, "inputEnabled": false], draft: "6"),
        queuedLevel(["value": 6.0, "inputEnabled": false], draft: "6"),
        queuedLevel(["omitted": true], draft: "6"),
    ]
    guard levels == [[6], [], [], [6], [], [2], [], [], [6], [6], []] else { fail("stale queued level: \(levels)") }
}

@MainActor
private func checkLaunchFeedback(_ session: TrainerBackendSession, descriptor: GameModuleDescriptor, root: URL) throws {
    // The peer only echoes fixture_edit. No application or launcher is opened.
    let absent = TrainerTargetObservation(isRunning: false, launchGeneration: 0)
    let seen = TrainerTargetObservation(isRunning: true, launchGeneration: 1)
    let launch = TrainerGameLaunch(limit: .milliseconds(30))
    var atFinalCheck: (() -> Void)?
    let services = TrainerModuleServices(descriptor: descriptor, session: session,
        logSink: TrainerLogSink(gameID: descriptor.id, homeDirectory: root), targetObservation: absent, launch: launch,
        refreshTargetPresence: { if !launch.isPending { atFinalCheck?() } })
    let commands = try TrainerCommandAdmissionTable(packCommands: [
        "fixture_edit", "fixture_launch_lost", "fixture_launch_declined", "status",
    ].map { name in
        TrainerCommandRule(name: name, timeoutSeconds: name == "fixture_launch_lost" ? 0.20 : requestTimeout,
                           requiresTrustedTarget: false, requiresTargetOwnership: name != "status", supportsOfflineIntent: false)
    })
    func model(_ command: String) throws -> TrainerPackModel {
        let declaration = #"""
        {"workbenchVersion":1,"session":{"refresh":{"command":"status"},"launch":{"command":"\#(command)"},
          "disconnect":{"command":"fixture_edit"}},"sections":[]}
        """#
        return TrainerPackModel(workbench: try JSONDecoder().decode(GamePackWorkbench.self, from: Data(declaration.utf8)),
            commands: commands, services: services)
    }
    let feedback = services.feedback
    let warning = "host.launchUnconfirmed"
    func warns() -> Bool { feedback.currentIssues.contains { $0.text.key == warning } }
    func submit(_ model: TrainerPackModel, during: () -> Void = {}) {
        feedback.clearNotice()
        model.launchActionFromHost?()
        guard launch.isSending else { fail("synthetic launch was not submitted") }
        during()
        guard waitUntil(waitBudget, { !launch.isPending && session.hasNothingPending }) else {
            fail("launch feedback kept the game pending")
        }
    }
    let accepted = try model("fixture_edit")
    submit(accepted)
    guard warns(), feedback.notice?.text.key == warning else { fail("missing launch expiry warning") }
    accepted.disconnectFromHost()
    guard waitUntil(waitBudget, { session.hasNothingPending }), !warns(), feedback.notice == nil else {
        fail("user disconnect retained an expired launch")
    }
    submit(accepted) { services.targetObservation = seen }
    guard !warns() else { fail("late acceptance reported an unconfirmed launch") }
    services.targetObservation = absent
    submit(accepted) { atFinalCheck = { [weak services] in services?.targetObservation = seen } }
    atFinalCheck = nil
    guard !warns() else { fail("launch warning preceded its final target check") }
    services.targetObservation = absent
    submit(accepted) { session.invalidateTargetObservation() }
    guard !warns() else { fail("launch expiry reached a replacement observation") }
    submit(accepted) { feedback.present("stub.specific", tone: .warning) }
    guard warns(), feedback.notice?.text.key == "stub.specific" else { fail("expiry overwrote a warning") }
    try submit(model("fixture_launch_declined"))
    guard !warns(), feedback.notice?.text.key == "stub.declined" else { fail("definite launch refusal was hidden") }
    let lost = try model("fixture_launch_lost")
    submit(lost)
    guard waitUntil(waitBudget, { session.currentStatus.notice == "host.backend.notice.recovered" && session.isRunning }),
          warns(), feedback.notice?.text.key == warning else { fail("Worker recovery hid the launch uncertainty") }
    services.targetObservation = seen
    guard !warns(), feedback.notice == nil else { fail("an observed game retained the launch warning") }
}

@MainActor
private func checkEditorReviews(_ session: TrainerBackendSession, commands: TrainerCommandAdmissionTable,
                                services: TrainerModuleServices, edits: () -> [[String: Any]]) throws {
    let declaration = #"""
    {"workbenchVersion":1,"session":{"refresh":{"command":"status"}},
     "sections":[{"id":"values","title":"stub.values","icon":"chart","groups":[{"kind":"editor","editor":{
       "id":"pair","title":"stub.pair","icon":"gift",
       "inputs":[{"kind":"choice","id":"first","title":"stub.first","param":"subject"},
                 {"kind":"choice","id":"second","title":"stub.second","param":"subject"},
                 {"kind":"number","id":"levelA","title":"stub.level","param":"level","dependsOn":"first",
                  "count":{"minimum":1,"maximum":10}},
                 {"kind":"number","id":"levelB","title":"stub.level","param":"level","dependsOn":"second",
                  "count":{"minimum":1,"maximum":10}},
                 {"kind":"choice","id":"gradeA","title":"stub.grade","param":"grade","dependsOn":"first"},
                 {"kind":"choice","id":"gradeB","title":"stub.grade","param":"grade","dependsOn":"second"}],
       "actions":[{"id":"takeA","button":"stub.take","confirmAdjustment":"stub.review","subject":"first",
                   "inputIDs":["first","levelA","gradeA"],"action":{"command":"fixture_edit"}},
                  {"id":"takeB","button":"stub.take","confirmAdjustment":"stub.review","subject":"second",
                   "inputIDs":["second","levelB","gradeB"],"action":{"command":"fixture_edit"}}],
       "layout":{"header":["levelA","levelB","gradeA","gradeB"],"rows":[["first","takeA"],["second","takeB"]],
                 "settingsSubject":"first","confirmSettingsChange":true}
    }},{"kind":"management"}]}]}
    """#
    let workbench = try GamePackWorkbench.validated(Data(declaration.utf8), commands: ["status", "fixture_edit"], prefix: "stub.",
        texts: ["stub.values", "stub.pair", "stub.first", "stub.second", "stub.level", "stub.grade", "stub.take", "stub.review"])
    let model = TrainerPackModel(workbench: workbench, commands: commands, services: services)
    let first = workbench.rows[0], second = workbench.rows[1]
    func report(_ level: Int, owner: String = "A", staleVariant: String? = nil,
                stalePermission: String? = nil, staleAction: String? = nil,
                left: String = "common", right: String = "common") {
        let controls: [String: Any] = [
            "first": ["selected": owner, "choices": [["id": owner]]], "second": ["selected": "B", "choices": [["id": "B"]]],
            "levelA": ["variants": [staleVariant ?? owner: ["value": 2]]], "levelB": ["variants": ["B": ["value": level]]],
            "gradeA": ["variants": [owner: ["selected": left, "choices": [["id": left]]]]],
            "gradeB": ["variants": ["B": ["selected": right, "choices": [["id": right]]]]],
            "takeA": ["binding": ["owner": "same"], "allowedSubjects": [stalePermission ?? owner],
                      "subjectActions": [staleAction ?? owner: ["hidden": false]]],
            "takeB": ["binding": ["owner": "same"], "allowedSubjects": ["B"]],
        ]
        model.applyBackendPayload(["workbench": ["connected": false, "controls": controls]])
        let valid = staleVariant == nil && stalePermission == nil && staleAction == nil
        guard (model.state != nil) == valid else { fail("wrong settings owner admission") }
    }
    // Capture exactly the values held by a rendered editor button.
    typealias Button = (row: TrainerPackModel.Row, intent: TrainerPackModel.ActionIntent, generation: UInt64)
    func button(_ row: TrainerPackModel.Row) -> Button {
        (row, model.actionIntent(row), model.controlGeneration(row.id))
    }
    func press(_ button: Button) -> [Int] {
        let before = edits().count
        model.perform(button.row, intent: button.intent, generation: button.generation, keepingInputs: true)
        guard waitUntil(waitBudget, { session.hasNothingPending }) else { fail("settings request did not settle") }
        return edits().dropFirst(before).map { $0["level"] as? Int ?? -1 }
    }
    report(7)
    guard press(button(second)).isEmpty, model.actionIntent(second).button.key == "stub.review" else { fail("missing review") }
    let reviewedSeven = button(second)
    report(9)
    guard press(reviewedSeven).isEmpty, press(button(second)) == [9] else { fail("confirmation sent a different level") }
    guard press(button(first)).isEmpty, press(button(first)) == [2] else { fail("unchanged review was lost") }
    let ordinary = button(first), field = first.inputs[1]
    let edited = trackInvalidation { _ = model.value(of: field, in: first) }
    let other = trackInvalidation { _ = model.value(of: second.inputs[1], in: second) }
    model.type("6", for: field, in: first, generation: model.inputGeneration(field, in: first))
    guard edited(), !other() else { fail("a numeric draft did not invalidate just its own field") }
    guard press(ordinary) == [6] else { fail("ordinary action did not follow the player's edit") }

    // A rendered callback expires with its inputs. An already submitted
    // request owns its values even when the player starts another edit.
    let submitted = button(first), before = edits().count
    session.send("read", operation: "fixture.read", interaction: .observation, announceSuccess: false)
    model.perform(first, intent: submitted.intent, generation: submitted.generation, keepingInputs: true)
    model.activateSettings(for: second)
    guard waitUntil(waitBudget, { session.hasNothingPending }),
          edits().dropFirst(before).map({ $0["level"] as? Int }) == [6] else { fail("a later edit cancelled a submitted level") }
    model.activateSettings(for: first)

    let composed = "é", decomposed = "e\u{301}"
    model.type("2", for: field, in: first, generation: model.inputGeneration(field, in: first))
    report(2, left: composed, right: decomposed)
    guard press(button(second)).isEmpty, press(button(second)) == [2],
          (edits().last?["grade"] as? String)?.utf8.elementsEqual(decomposed.utf8) == true else {
        fail("a different grade skipped review or used the old wire ID")
    }
    report(2, owner: composed)
    guard press(button(first)) == [2] else { fail("unchanged settings need no review") }
    for replacement in [decomposed, "other"] {
        let revision = model.inputGeneration(field, in: first)
        model.type("4", for: field, in: first, generation: revision)
        let stale = button(first)
        report(2, owner: composed)
        guard model.value(of: field, in: first)?.numberText == "4" else { fail("matching owner lost its draft") }
        report(2, owner: replacement)
        guard model.value(of: field, in: first)?.numberText == "2" else { fail("another subject inherited a draft") }
        report(2, owner: composed)
        model.type("6", for: field, in: first, generation: revision)
        guard press(stale).isEmpty, press(button(first)) == [2] else { fail("a previous editor survived a subject round trip") }
    }
    report(2, owner: decomposed, staleVariant: composed)
    report(2, owner: decomposed, stalePermission: composed)
    report(2, owner: decomposed, staleAction: composed)
    report(2, owner: decomposed)
}

@MainActor
private func checkReplyCallbacks(args: [String]) throws {
    if args.count != 4 { fail("expected python + worker + receipt vectors") }
    let data = try Data(contentsOf: URL(fileURLWithPath: args[3]))
    let vectors = try JSONSerialization.jsonObject(with: data) as! [String: Any]
    let process = BackendProcess(
        executableURL: URL(fileURLWithPath: args[1]),
        argumentsPrefix: ["-u"],
        forceKillDelay: 0.10
    )
    let session = TrainerBackendSession(client: BackendClient(process: process))
    let descriptor = GameModuleDescriptor(
        id: "test",
        displayName: "", targetProcessName: "", targetBundleIdentifier: "",
        expectedHostProtocolVersion: 6,
        expectedModuleProtocolVersion: 5, supportsSaveManagement: false
    )

    var applied: [[String: Any]] = []
    var retired: [([String: Any], Bool)] = []
    try session.start(
        descriptor: descriptor,
        backendScriptURL: URL(fileURLWithPath: args[2]),
        applyPayload: { applied.append($0) },
        resetGameState: {},
        log: { _ in },
        targetPresence: { (true, 42) },
        applyStalePayload: { retired.append(($0, $1)) }
    )

    var blocking: [String: Bool] = [:]
    session.observeStatus { _, current in
        if current.busy { blocking[current.operation.key] = current.blocksFollowingAction }
    }
    var events: [String] = []
    var snapshots = 0
    var listStarted = false
    session.send(
        "core.save.list", params: ["receipt": vectors["success"]!],
        operation: "list", interaction: .observation,
        started: { listStarted = true },
        reply: { reply in
            guard let save = reply.save else { fail("Core data did not reach the typed reply") }
            snapshots = save.snapshots?.count ?? 0
            if save.snapshots?.first?["storageBytes"] != .integer(9_007_199_254_740_993)
                || save.pendingRestore != .null || save.pendingRestoreSnapshotIds != []
                || save.retention != nil || save.operation?["staged"] != .bool(true) {
                fail("typed Core reply changed numeric precision, nulls, or independent fields")
            }
            events.append("reply")
        },
        completion: { ok in
            if !ok { fail("core request failed") }
            events.append("completion")
        }
    )
    if !session.currentStatus.busy || session.currentStatus.blocksFollowingAction || listStarted
        || session.currentStatus.operation.key != "list" {
        fail("initial observation greeting changed its admission or reported execution")
    }
    if !waitUntil(waitBudget, { events.count == 2 }) { fail("core callback did not complete") }
    if events != ["reply", "completion"] || !listStarted || session.currentStatus.busy {
        fail("reply/completion order or greeting-to-execution transition changed: \(events)")
    }
    if snapshots != 1 { fail("request-specific reply did not receive Core payload") }
    if !applied.isEmpty { fail("Core payload leaked into game applyPayload") }

    var failureReply: BackendReply? = nil
    var failureDone: Bool? = nil
    session.send(
        "fail", params: ["receipt": vectors["refusal"]!],
        operation: "failure",
        reply: { failureReply = $0 },
        completion: { failureDone = $0 }
    )
    if !waitUntil(waitBudget, { failureReply != nil && failureDone != nil }) { fail("failure callback did not complete") }
    guard blocking["list"] == false, blocking["failure"] == true else {
        fail("observation blocked a following action or leaked into the next barrier")
    }
    if failureDone != false { fail("failure completion unexpectedly succeeded") }
    guard let failure = failureReply?.failure else { fail("failure value missing") }
    if failure.code != "fixture_failure" { fail("wrong failure code") }
    if failure.presentation != "Visible failure" { fail("wrong failure presentation") }
    if failure.diagnostic != "developer detail" { fail("wrong failure diagnostic") }
    if failure.recoveryPath != "/tmp/recovery-copy" { fail("wrong recovery path") }
    if failure.presentationArguments != ["first argument", "second argument"] || failure.outcomeUnknown {
        fail("valid error arguments or outcome flag did not reach the callback")
    }
    if applied.count != 1 || applied[0]["observed"] as? Bool != true {
        fail("optional game state did not reach the payload handler")
    }

    var gameDone = false
    session.send("status", operation: "status", completion: { ok in gameDone = ok })
    if !waitUntil(waitBudget, { gameDone && applied.count >= 2 }) { fail("game payload was not applied") }
    if applied.count != 2 || applied[1]["connected"] as? Bool != true {
        fail("a late receipt changed the game payload")
    }

    func scoped(_ name: String, _ evidence: [String: Any], _ payload: [String: Any],
                retireSamePID: Bool = false, success: Bool = true) -> BackendReply {
        var outcome: BackendReply?
        var completed: Bool?
        let receipt: [String: Any] = success
            ? ["ok": true, "result": payload, "targetScope": evidence]
            : ["ok": false, "state": payload, "targetScope": evidence,
               "error": ["code": "refused", "presentation": "fixture.refused"]]
        session.send("fixture.scope", params: ["receipt": receipt], operation: name,
                     started: { if retireSamePID { session.invalidateTargetObservation() } },
                     reply: { outcome = $0 }, completion: { completed = $0 })
        if !waitUntil(waitBudget, { completed != nil }) || completed != success {
            fail("\(name): an observation decision changed command settlement")
        }
        guard let outcome else { fail("\(name): missing exact reply callback") }
        return outcome
    }

    // Busy clears before a reply callback, even when another request
    // already has the next slot and could supersede the refreshed owner.
    var editAdmission: [Bool] = []
    for _ in 0..<2 {
        session.send("status", operation: "read", reply: { reply in
            editAdmission.append(session.canCommitEdit(after: reply))
        })
    }
    if !waitUntil(waitBudget, { editAdmission.count == 2 }) || editAdmission != [false, true] {
        fail("a refresh offered the wrong follow-up write slot")
    }
    let refused = scoped("failed read", ["kind": "process", "pid": 42], [:], success: false)
    if session.canCommitEdit(after: refused) { fail("a failed read admitted an edit") }

    let current = scoped("current sparse reply", ["kind": "process", "pid": 42], ["health": 81])
    if !session.acceptsCurrentReply(current) || applied.last?["health"] as? Int != 81 {
        fail("a verified sparse observation did not reach the current renderer/export")
    }
    let wrong = scoped("different process", ["kind": "process", "pid": 41], ["health": 10])
    if session.acceptsCurrentReply(wrong) || retired.last?.0["health"] as? Int != 10 || retired.last?.1 != true {
        fail("a prior PID was accepted")
    }
    let explicitNull = scoped("unproven process", ["kind": "process", "pid": NSNull()], ["health": 11])
    if session.acceptsCurrentReply(explicitNull) || retired.last?.0["health"] as? Int != 11 {
        fail("an explicitly unknown PID inherited current process evidence")
    }
    let reset = scoped("same-PID owner reset", ["kind": "process", "pid": 42], ["health": 1], retireSamePID: true)
    if session.acceptsCurrentReply(reset) || session.canCommitEdit(after: reset)
        || retired.last?.0["health"] as? Int != 1 {
        fail("a matching PID superseded the observation epoch")
    }
    let independent = scoped("independent profile", ["kind": "independent"], ["profile": "stored"], retireSamePID: true)
    if !independent.targetAccepted || applied.last?["profile"] as? String != "stored"
        || session.acceptsCurrentReply(independent) {
        fail("an independent result was lost or reused as a diagnostic")
    }
    let staleError = scoped("retired error with committed receipt", ["kind": "process", "pid": 42],
                            ["profile": "retained", "action": "completed"], retireSamePID: true, success: false)
    if staleError.failure?.code != "refused" || retired.last?.0["profile"] as? String != "retained"
        || retired.last?.0["action"] as? String != "completed" {
        fail("stale projection lost the durable effect or exact failure receipt")
    }

    try checkQueuedPackControls(session, descriptor: descriptor, root: URL(fileURLWithPath: args[2]).deletingLastPathComponent()) {
        applied.compactMap { $0["edited"] as? [String: Any] }
    }
    try checkLaunchFeedback(session, descriptor: descriptor, root: URL(fileURLWithPath: args[2]).deletingLastPathComponent())
    session.stop()
    _ = waitUntil(waitBudget) { !session.isStarted }

    func checkUnconfirmedReceipt(_ name: String, _ receipt: [String: Any],
                                 requiresTrustedTarget: Bool = true, recover: Bool = false) throws {
        let fixtureProcess = BackendProcess(executableURL: URL(fileURLWithPath: args[1]), argumentsPrefix: ["-u"], forceKillDelay: 0.10)
        let fixture = TrainerBackendSession(client: BackendClient(process: fixtureProcess))
        defer {
            fixture.stop()
            if !waitUntil(waitBudget, { !fixture.isStarted }) { fail("\(name): fixture worker did not stop") }
        }
        try fixture.start(descriptor: descriptor, backendScriptURL: URL(fileURLWithPath: args[2]),
            applyPayload: { _ in fail("\(name): unconfirmed receipt applied a game payload") },
            resetGameState: {}, log: { _ in })
        let generation = fixture.lifecycleID
        let command = requiresTrustedTarget ? "fixture.change" : "core.save.backup"
        var activeFailure: BackendFailure?
        var activeDone: [Bool] = []
        var queuedFailure: BackendFailure?
        var queuedDone: [Bool] = []
        fixture.send(command, params: ["receipt": receipt], operation: command,
            requiresTrustedTarget: requiresTrustedTarget,
            reply: { _ in fail("\(name): unconfirmed receipt reached the reply callback") },
            failed: { activeFailure = $0 }, completion: { activeDone.append($0) })
        fixture.send("fixture.queued", operation: "queued change",
            started: { fail("\(name): queued change was dispatched") }, failed: { queuedFailure = $0 },
            completion: { queuedDone.append($0) })
        if !waitUntil(waitBudget, { !activeDone.isEmpty && !queuedDone.isEmpty }) {
            fail("\(name): active and queued requests did not settle")
        }
        if activeDone != [false] || activeFailure?.code != "backend_protocol_error" || activeFailure?.outcomeUnknown != true {
            fail("\(name): active request did not retain its unconfirmed outcome")
        }
        if queuedDone != [false] || queuedFailure?.code != "backend_cancelled" || queuedFailure?.outcomeUnknown != false {
            fail("\(name): unsent work did not receive a separate cancellation")
        }
        if fixture.currentStatus.requiresTargetRestart != requiresTrustedTarget {
            fail("\(name): unconfirmed outcome was assigned to the wrong owner")
        }
        if recover {
            if !waitUntil(waitBudget, { fixture.currentStatus.notice == "host.backend.notice.recovered" && fixture.isRunning }) {
                fail("\(name): worker did not recover from an unusable receipt")
            }
            if fixture.lifecycleID == generation || fixture.currentStatus.requiresTargetRestart != requiresTrustedTarget {
                fail("\(name): worker recovery changed target trust")
            }
            if requiresTrustedTarget {
                var sameTargetFailure: BackendFailure?
                fixture.send("fixture.change", operation: "same target",
                    started: { fail("\(name): same target dispatched new work after recovery") },
                    failed: { sameTargetFailure = $0 })
                if sameTargetFailure?.presentation != "host.backend.error.targetRestartRequired" {
                    fail("\(name): same target did not receive restart guidance")
                }
                fixture.targetLifetimeChanged()
                if fixture.currentStatus.requiresTargetRestart { fail("\(name): new target did not restore trust") }
            }
            var readDone: Bool?
            fixture.send("core.save.list", operation: "list", requiresTrustedTarget: false,
                completion: { readDone = $0 })
            if !waitUntil(waitBudget, { readDone != nil }) || readDone != true {
                fail("\(name): new worker could not deliver a confirmed receipt")
            }
        }
    }

    let incompleteReceipts = vectors["invalid"] as! [String: [String: Any]]
    for (name, receipt) in incompleteReceipts {
        try checkUnconfirmedReceipt(name, receipt, recover: name == "missing status")
    }
    try checkUnconfirmedReceipt("unconfirmed disk write", ["ok": true], requiresTrustedTarget: false, recover: true)
    print("backend_reply_callbacks_ok")
}

@MainActor
private func checkSessionRecovery(args: [String]) throws {
    // The disposable Pack worker is this same native harness. Accept only its
    // manifest and module arguments, never Python flags or another script.
    if args.count == 4 && args[2] == "--game" && args[3] == "test" {
        let manifest = URL(fileURLWithPath: args[1])
        let declaration = try JSONDecoder().decode(GamePackManifest.self, from: Data(contentsOf: manifest))
        guard manifest.lastPathComponent == GamePackManifest.fileName, declaration.id == "test",
              declaration.moduleProtocolVersion == 5, declaration.worker.path == "worker/test-worker" else { fail("wrong pack manifest") }
        while let line = readLine() {
            let request = try JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
            var result: [String: Any] = ["native": true]
            if request["command"] as? String == "hello" {
                result["backendVersion"] = "fixture"
                result["hostProtocolVersion"] = 6
                result["game"] = ["id": "test"]
            }
            let reply: [String: Any] = ["type": "result", "id": request["id"]!, "protocolVersion": 6,
                "moduleProtocolVersion": 5, "gameID": "test", "ok": true, "result": result]
            FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: reply) + Data([10]))
        }
        return
    }
    if args.count != 2 { fail("expected worker path") }
    let worker = args[1]
    let descriptor = GameModuleDescriptor(id: "test", displayName: "", targetProcessName: "", targetBundleIdentifier: "",
                                          expectedHostProtocolVersion: 6, expectedModuleProtocolVersion: 5,
                                          supportsSaveManagement: false)
    let backendProcess = BackendProcess(
        executableURL: URL(fileURLWithPath: ProcessInfo.processInfo.environment["MGT_DEV8_PYTHON"]!),
        argumentsPrefix: ["-u"],
        maxStdoutBufferBytes: 1_048_576,
        forceKillDelay: 0.10
    )
    let backendClient = BackendClient(process: backendProcess, maxQueueDepth: 1)
    let session = TrainerBackendSession(client: backendClient)
    var states: [TrainerBackendStatus] = []
    var payloadCommands: [String] = []
    var hostLogs: [String] = []
    var backendLogs: [String] = []
    var expectingActionReceipt = false
    var actionReceiptApplied = false
    var errorBeforeActionReceipt = false
    var admittedDuringReply = false
    var duringReplyStarted = false
    var duringReplyDone: Bool?

    session.observeStatus { _, state in
        states.append(state)
        if expectingActionReceipt, !state.busy, !actionReceiptApplied, !admittedDuringReply {
            admittedDuringReply = true
            session.send("queued-during-unknown-status", operation: "must-not-run",
                coalesceKey: "unknown-queue", started: { duringReplyStarted = true },
                    completion: { duringReplyDone = $0 })
        }
        if expectingActionReceipt, state.errorCode == "outcome_unknown", !actionReceiptApplied {
            errorBeforeActionReceipt = true
        }
    }
    try session.start(
        descriptor: descriptor,
        backendScriptURL: URL(fileURLWithPath: worker),
        applyPayload: { payload in
            if let command = payload["command"] as? String { payloadCommands.append(command) }
            if let receipt = payload["lastAction"] as? [String: Any], receipt["outcome"] as? String == "outcome_unknown" {
                actionReceiptApplied = true
            }
        },
        resetGameState: {},
        log: { hostLogs.append($0) },
        backendLog: { backendLogs.append($0) }
    )
    if !session.currentStatus.backendAvailable { fail("backend not available after start") }

    // A first barrier must reserve UI admission while the private greeting
    // runs, without logging a fake request ID or uncertain write. A target
    // observation retired during that greeting cancels the unsent action.
    do {
        let initialStates = states.count
        var started = false
        var done: Bool?
        var failure: BackendFailure?
        session.send("coalesced-before-greeting", operation: "initial barrier", operationArguments: ["owner"],
                     coalesceKey: "startup-slot", started: { started = true }, failed: { failure = $0 }, completion: { done = $0 })
        if !session.currentStatus.busy || !session.currentStatus.blocksFollowingAction
            || session.currentStatus.operation.key != "initial barrier"
            || session.currentStatus.operation.arguments != ["owner"]
            || backendClient.lastDispatchedRequestID != nil || started {
            fail("private greeting did not reserve the initial barrier without execution")
        }
        var replacedDone: Bool?
        var replacedFailure: BackendFailure?
        session.send("stale-before-greeting", operation: "replacement observation", interaction: .observation,
                     coalesceKey: "startup-slot", started: { started = true },
                     failed: { replacedFailure = $0 }, completion: { replacedDone = $0 })
        if done != false || failure?.code != "backend_cancelled" || failure?.outcomeUnknown != false || started
            || !session.currentStatus.busy || session.currentStatus.blocksFollowingAction
            || session.currentStatus.operation.key != "replacement observation" {
            fail("coalescing the unsent first command did not transfer pending admission")
        }
        session.invalidateTargetObservation()
        if !waitUntil(waitBudget, { replacedDone != nil }) || replacedDone != false || started
            || replacedFailure?.code != "backend_cancelled" || replacedFailure?.outcomeUnknown != false
            || session.currentStatus.busy || session.currentStatus.blocksFollowingAction
            || session.currentStatus.requiresTargetRestart || backendClient.lastDispatchedRequestID != nil
            || !payloadCommands.isEmpty || !session.currentStatus.operation.key.isEmpty
            || states.dropFirst(initialStates).contains(where: { $0.requiresTargetRestart }) {
            fail("stale greeting admission did not drain as known-unsent work")
        }
    }

    // Private hello mismatch, process loss/recovery and explicit stop all
    // settle the unsent first barrier without inventing execution evidence.
    for game in ["hello-empty", "hello-exit", "hello-stop"] {
        let client = BackendClient(process: BackendProcess(
            executableURL: URL(fileURLWithPath: ProcessInfo.processInfo.environment["MGT_DEV8_PYTHON"]!),
            argumentsPrefix: ["-u"], forceKillDelay: 0.10))
        let fixture = TrainerBackendSession(client: client)
        var history: [TrainerBackendStatus] = []
        var applied = 0
        try fixture.start(descriptor: GameModuleDescriptor(id: game, displayName: "", targetProcessName: "", targetBundleIdentifier: "",
            expectedHostProtocolVersion: 6,
            expectedModuleProtocolVersion: 5, supportsSaveManagement: false), backendScriptURL: URL(fileURLWithPath: worker),
            applyPayload: { _ in applied += 1 }, resetGameState: {}, log: { _ in })
        fixture.observeStatus { _, status in history.append(status) }
        var started = false
        var failures: [BackendFailure] = []
        var completions: [Bool] = []
        fixture.send("initial-failure-mutation", operation: "initial barrier", started: { started = true },
                     failed: { failures.append($0) }, completion: { completions.append($0) })
        if !fixture.currentStatus.busy || !fixture.currentStatus.blocksFollowingAction
            || client.lastDispatchedRequestID != nil {
            fail("\(game): initial barrier was not pending")
        }
        if game == "hello-stop" { fixture.stop() }
        let settled = waitUntil(waitBudget) {
            completions.count == 1 && !fixture.currentStatus.busy
                && (game == "hello-exit" ? fixture.currentStatus.notice == "host.backend.notice.recovered" : !client.isStarted)
        }
        if !settled || completions != [false] || failures.map(\.code) != ["backend_cancelled"]
            || started || client.lastDispatchedRequestID != nil || applied != 0
            || history.contains(where: { $0.requiresTargetRestart || $0.unresolvedOutcome != nil })
            || (game == "hello-empty" && fixture.currentStatus.protocolCompatible) {
            fail("\(game): private greeting leaked execution or failed to release admission")
        }
        fixture.stop()
        if !waitUntil(waitBudget, { !client.isStarted }) { fail("\(game): fixture did not stop") }
    }

    // A missing installed Pack component must not redirect the selected module
    // to the unrelated injected peer, even when that peer's path is supplied.
    do {
        let directory = URL(fileURLWithPath: worker).deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent("测试.mgtpack")
        let helper = directory.appendingPathComponent("worker/test-worker")
        let manifest = directory.appendingPathComponent(GamePackManifest.fileName)
        let fm = FileManager.default
        try fm.createDirectory(at: helper.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: URL(fileURLWithPath: args[0]), to: helper)
        let workerBytes = try Data(contentsOf: helper)
        let hash = try GamePackValidator.sha256Hex(of: workerBytes)
        let declaration = GamePackManifest(
            packSchemaVersion: GamePackManifest.currentSchemaVersion,
            id: "test", displayName: "Owned Worker Fixture", packVersion: "1.0.0", moduleProtocolVersion: 5,
            hostProtocolRange: .init(exact: 6), requiredCoreCapabilities: ["file_channel_v1"],
            worker: .init(path: "worker/test-worker", architectures: ["arm64", "x86_64"], sha256: hash,
                          signingIdentifier: "com.example.mgt.test-worker"),
            targetApplication: .init(processName: "MGT Fixture", bundleIdentifier: "com.example.mgt.test"),
            steamAppId: nil, saveManagement: nil, supportedBuild: nil,
            capabilities: .init(recoversLostOutcomes: false, quitResetSettingsPaths: [], presentationKeyPrefix: "ownedFixture."),
            commands: [], resources: [], files: [.init(path: "worker/test-worker", sha256: hash, bytes: Int64(workerBytes.count))])
        let manifestBytes = try JSONEncoder().encode(declaration)
        try manifestBytes.write(to: manifest)
        let location = try GamePackLocation.loadStandalonePack(at: directory)
        let native = try location.makeDescriptor()
        let selected = try TrainerBackendSession(packLocation: location)
        func startSelected() throws {
            try selected.start(descriptor: native, backendScriptURL: URL(fileURLWithPath: worker),
                               applyPayload: { _ in }, resetGameState: {}, log: { _ in })
        }
        for missing in [helper, manifest] {
            let kept = missing == helper ? workerBytes : manifestBytes
            try fm.removeItem(at: missing)
            do {
                try startSelected()
                fail("missing Pack component fell back to injected peer")
            } catch {
                guard selected.currentStatus.isStartFailure, !selected.isStarted,
                      error.localizedDescription.contains(missing.path) else { fail("bad startup diagnostic: \(error)") }
            }
            try kept.write(to: missing)
            if missing == helper { try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path) }
        }
        // Neither an incompatible Pack descriptor nor an injected client
        // without its explicit fixture entrypoint may discover another worker.
        let injected = TrainerBackendSession(client: BackendClient(process: BackendProcess(executableURL: helper)))
        for (candidate, entry) in [(selected, Optional(URL(fileURLWithPath: worker))), (injected, nil)] {
            do {
                try candidate.start(descriptor: descriptor, backendScriptURL: entry, applyPayload: { _ in },
                                    resetGameState: {}, log: { _ in })
                fail("unconfigured session unexpectedly selected a worker")
            } catch {
                guard candidate.currentStatus.isStartFailure, !candidate.isStarted else {
                    fail("unconfigured session did not publish startup failure")
                }
            }
        }
        try startSelected()
        for attempt in 0...1 {
            if attempt == 1 {
                selected.restart()
                guard waitUntil(waitBudget, { selected.currentStatus.notice == "host.backend.notice.restarted" }) else {
                    fail("native restart did not settle")
                }
            }
            var nativeReply: Bool?
            selected.send("hello", operation: "hello", reply: { nativeReply = $0.result?["native"] as? Bool })
            guard waitUntil(waitBudget, { nativeReply == true }), session.isRunning else { fail("wrong worker selected") }
        }
        selected.stop()
        guard waitUntil(waitBudget, { !selected.isStarted }) else { fail("helper did not exit") }

        // A manual recovery scheduled without a live worker can be cancelled
        // before the actor first runs it. No old task may launch another process.
        let stoppedGeneration = selected.lifecycleID
        selected.restart()
        if !selected.currentStatus.busy { fail("manual recovery was never scheduled") }
        selected.stop()
        _ = waitUntil(0.15) { selected.isStarted }
        if selected.isStarted || selected.lifecycleID != stoppedGeneration {
            fail("cancelled recovery resurrected a stopped process")
        }
    }

    func waitForRecovery(after stateIndex: Int, notice: String) {
        var sawUnavailable = false
        let ok = waitUntil(waitBudget) {
            if states.dropFirst(stateIndex).contains(where: { !$0.backendAvailable }) { sawUnavailable = true }
            return sawUnavailable && session.currentStatus.backendAvailable && session.currentStatus.notice.contains(notice) && !session.currentStatus.busy
        }
        if !ok { fail("recovery did not complete: \(notice) status=\(session.currentStatus)") }
    }

    // A local write may reach disk before its worker exits without a receipt.
    // A sibling's in-flight read stays owned by the sibling across recovery.
    do {
        let scratch = URL(fileURLWithPath: worker).deletingLastPathComponent()
        let sibling = TrainerBackendSession(client: BackendClient(process: BackendProcess(
            executableURL: URL(fileURLWithPath: ProcessInfo.processInfo.environment["MGT_DEV8_PYTHON"]!),
            argumentsPrefix: ["-u"], forceKillDelay: 0.10)))
        let siblingDescriptor = GameModuleDescriptor(id: "sibling", displayName: "", targetProcessName: "", targetBundleIdentifier: "",
                                                    expectedHostProtocolVersion: 6,
                                                    expectedModuleProtocolVersion: 5, supportsSaveManagement: false)
        var siblingResets = 0
        try sibling.start(descriptor: siblingDescriptor, backendScriptURL: URL(fileURLWithPath: worker),
                          applyPayload: { _ in }, resetGameState: { siblingResets += 1 }, log: { _ in })
        let siblingGeneration = sibling.lifecycleID
        var siblingUnavailable = false
        sibling.observeStatus { _, state in
            if !state.backendAvailable { siblingUnavailable = true }
        }
        var siblingReplies: [String] = []
        var siblingCompletions: [Bool] = []
        sibling.send("held-sibling-read", operation: "read sibling save", timeout: requestTimeout + waitBudget,
                     requiresTrustedTarget: false,
                     reply: { siblingReplies.append($0.gameID) },
                     completion: { siblingCompletions.append($0) })
        if !sibling.currentStatus.busy || !sibling.currentStatus.blocksFollowingAction
            || sibling.currentStatus.operation.key != "read sibling save" {
            fail("initial sibling barrier did not block while greeting")
        }
        let reading = scratch.appendingPathComponent("sibling-reading")
        if !waitUntil(waitBudget, { FileManager.default.fileExists(atPath: reading.path) }) {
            fail("sibling worker did not start its read")
        }

        let startIndex = states.count
        let generation = session.lifecycleID
        var writeFailures: [BackendFailure] = []
        var writeCompletions: [Bool] = []
        session.send("commit-before-exit", operation: "save offline", timeout: requestTimeout,
                     requiresTrustedTarget: false,
                     failed: { writeFailures.append($0) }, completion: { writeCompletions.append($0) })
        waitForRecovery(after: startIndex, notice: "host.backend.notice.recovered")
        if session.lifecycleID == generation || session.currentStatus.requiresTargetRestart
            || writeCompletions != [false] || writeFailures.map(\.outcomeUnknown) != [true] {
            fail("offline write loss did not preserve its own uncertain result")
        }
        if !sibling.currentStatus.busy || !siblingReplies.isEmpty || !siblingCompletions.isEmpty {
            fail("recovering a worker prematurely settled its sibling's held read")
        }
        try Data().write(to: scratch.appendingPathComponent("release-sibling"), options: .atomic)
        if !waitUntil(waitBudget, { !siblingCompletions.isEmpty }) || siblingReplies != ["sibling"]
            || siblingCompletions != [true] || sibling.lifecycleID != siblingGeneration
            || siblingUnavailable || siblingResets != 0 {
            fail("a sibling worker exit disturbed the surviving worker or its reply")
        }
        sibling.stop()
        if !waitUntil(waitBudget, { !sibling.isStarted }) { fail("sibling worker did not stop") }
    }

    // A hard child crash is recovered globally without any module-specific restart code.
    // Per-request start is execution evidence, not acceptance/queueing evidence.
    do {
        var events: [String] = []
        session.send("slow", operation: "slow", timeout: requestTimeout,
                     started: { events.append("start-slow") },
                     completion: { _ in events.append("finish-slow") })
        if !waitUntil(waitBudget, { events == ["start-slow"] }) { fail("first business request did not start after greeting") }
        session.send("queued", operation: "queued", timeout: requestTimeout,
                     started: { events.append("start-queued") },
                     completion: { _ in events.append("finish-queued") })
        if events != ["start-slow"] { fail("queued request was reported started before execution: \(events)") }
        var rejectedStarted = false
        var rejectedCompletion: Bool? = nil
        session.send("overflow", operation: "overflow", timeout: requestTimeout,
                     started: { rejectedStarted = true }, completion: { rejectedCompletion = $0 })
        if rejectedStarted || rejectedCompletion != false { fail("queue-full request started or retained its completion") }
        if !session.currentStatus.busy || session.currentStatus.errorCode != "backend_queue_full" {
            fail("queue-full rejection hid the active request: \(session.currentStatus)")
        }
        if !waitUntil(waitBudget, { events.count == 4 }) { fail("request start/completion callbacks did not settle") }
        if events != ["start-slow", "finish-slow", "start-queued", "finish-queued"] {
            fail("request start/completion callbacks changed FIFO order: \(events)")
        }
    }

    do {
        let startIndex = states.count
        let workerGeneration = session.lifecycleID
        var crashCompletion: Bool? = nil
        session.send("crash", operation: "crash", timeout: requestTimeout, completion: { crashCompletion = $0 })
        waitForRecovery(after: startIndex, notice: "host.backend.notice.recovered")
        if crashCompletion != false { fail("crash request completion must fail") }
        if session.currentStatus.unresolvedOutcome == nil {
            fail("worker recovery erased the unknown in-flight action result: \(session.currentStatus)")
        }
        if !session.currentStatus.requiresTargetRestart { fail("crashed in-flight action did not constrain its target") }
        if session.lifecycleID == workerGeneration { fail("recovery reused the departed worker generation") }
        var rejected: Bool? = nil
        var rejectedStarted = false
        var rejectedFailure: BackendFailure?
        session.send("rejected-after-crash", operation: "unsafe", started: { rejectedStarted = true },
                     failed: { rejectedFailure = $0 }, completion: { rejected = $0 })
        if rejected != false || rejectedStarted { fail("same-target work crossed the unknown outcome gate") }
        if rejectedFailure?.presentation != "host.backend.error.targetRestartRequired"
            || rejectedFailure?.outcomeUnknown != false {
            fail("gate refusal did not direct a game restart for unsent work: \(String(describing: rejectedFailure))")
        }
        if hostLogs.contains(where: { $0.contains("Backend exited status=") }) {
            fail("backend termination evidence leaked into the Host stream")
        }
        if !backendLogs.contains(where: { $0.contains("Backend exited status=7") }) {
            fail("backend termination evidence did not reach the Backend stream")
        }
        var ping: Bool? = nil
        session.send("ping-after-crash", operation: "ping", timeout: requestTimeout,
                     requiresTrustedTarget: false, completion: { ping = $0 })
        if !waitUntil(waitBudget, { ping != nil }) || ping != true { fail("recovered backend cannot accept request") }
        if session.currentStatus.unresolvedOutcome == nil { fail("safe request hid the unresolved action") }
        // Neither the recovered worker nor later requests may put another name on the warning.
        if session.currentStatus.unresolvedOutcome?.action?.key != "crash" {
            fail("the unknown result does not name its action: \(session.currentStatus.errorText)")
        }
        session.targetLifetimeChanged()
        if session.currentStatus.requiresTargetRestart || session.currentStatus.errorCode != nil
            || session.currentStatus.unresolvedOutcome?.action != nil {
            fail("definitive new target lifetime did not release its predecessor's gate")
        }
    }

    // A timeout is outcome-unknown: stop/recover the worker but never replay the request.
    do {
        let startIndex = states.count
        var hangCompletion: Bool? = nil
        var hangFailure: BackendFailure?
        session.send("hang", operation: "hang", operationArguments: ["detail"], timeout: 0.15, failed: { hangFailure = $0 }, completion: { hangCompletion = $0 })
        var queuedStarted = false
        var queuedCompletion: Bool? = nil
        var queuedFailure: BackendFailure?
        session.send("cancelled-on-timeout", operation: "cancelled", timeout: requestTimeout,
                     started: { queuedStarted = true }, failed: { queuedFailure = $0 }, completion: { queuedCompletion = $0 })
        waitForRecovery(after: startIndex, notice: "host.backend.notice.recovered")
        if hangCompletion != false { fail("timeout request completion must fail") }
        if queuedStarted || queuedCompletion != false { fail("terminal cancellation started or retained a queued request") }
        if hangFailure?.outcomeUnknown != true || queuedFailure?.outcomeUnknown != false {
            fail("active unknown action and unsent queued work lost their separate outcomes")
        }
        var ping: Bool? = nil
        session.send("ping-after-timeout", operation: "ping", timeout: requestTimeout,
                     requiresTrustedTarget: false, completion: { ping = $0 })
        if !waitUntil(waitBudget, { ping != nil }) || ping != true { fail("timeout recovery backend cannot accept request") }
        if session.currentStatus.unresolvedOutcome == nil || !session.currentStatus.requiresTargetRestart {
            fail("timeout recovery lost the unknown action or its target constraint")
        }
        let timedOut = session.currentStatus.unresolvedOutcome?.action
        if timedOut?.key != "hang" || timedOut?.arguments != ["detail"] {
            fail("the timed-out action is not named: \(session.currentStatus.errorText)")
        }
    }

    // Explicit restart works while the worker is already running; no focus/UI round trip is required by the runtime layer.
    do {
        let startIndex = states.count
        session.restart()
        waitForRecovery(after: startIndex, notice: "host.backend.notice.restarted")
        if !session.currentStatus.requiresTargetRestart { fail("manual worker restart released target trust") }
        session.targetLifetimeChanged()
        var ping: Bool? = nil
        session.send("ping-after-manual", operation: "ping", timeout: requestTimeout, completion: { ping = $0 })
        if !waitUntil(waitBudget, { ping != nil }) || ping != true { fail("manual restart backend cannot accept request") }
    }

    // A read-only Save Manager request may have an unknown reply without creating
    // a sticky game-target mutation gate. The next read and offline-intent action
    // remain available because this command never crossed the game boundary.
    do {
        session.targetLifetimeChanged()
        var readDone: Bool? = nil
        var readReply: BackendReply?
        session.send("read-only-unknown", operation: "save inventory", requiresTrustedTarget: false,
                     reply: { readReply = $0 }, completion: { readDone = $0 })
        if !waitUntil(waitBudget, { readDone != nil }) || readDone != false
            || readReply?.failure?.outcomeUnknown != true {
            fail("read-only listing did not preserve its individual unknown receipt")
        }
        if session.currentStatus.requiresTargetRestart {
            fail("read-only listing created a game-target mutation gate")
        }
        var nextRead: Bool? = nil
        session.send("ping-after-read-only-unknown", operation: "save inventory", requiresTrustedTarget: false,
                     completion: { nextRead = $0 })
        if !waitUntil(waitBudget, { nextRead != nil }) || nextRead != true
            || session.currentStatus.unresolvedOutcome != nil {
            fail("a successful read remained blocked by a prior read-only unknown result")
        }
        var offlineIntent: Bool? = nil
        session.send("offline-intent-after-read-only-unknown", operation: "desired settings",
                     requiresTrustedTarget: false, completion: { offlineIntent = $0 })
        if !waitUntil(waitBudget, { offlineIntent != nil }) || offlineIntent != true {
            fail("a read-only unknown result blocked a subsequent offline-intent mutation")
        }
    }

    // A trustworthy action receipt precedes exit; recovery retains its success.
    do {
        let startIndex = states.count
        var receipt: Bool? = nil
        session.send("receipt-then-exit", operation: "receipt", completion: { receipt = $0 })
        waitForRecovery(after: startIndex, notice: "host.backend.notice.recovered")
        if receipt != true || session.currentStatus.requiresTargetRestart || session.currentStatus.errorCode != nil {
            fail("a confirmed action was reclassified by the later worker exit")
        }
        var encodeFailure: BackendFailure?
        var encodeCompletion: Bool?
        session.send("invalid-before-write", params: ["value": Double.nan], operation: "invalid",
            failed: { encodeFailure = $0 }, completion: { encodeCompletion = $0 })
        if !waitUntil(waitBudget, { encodeCompletion != nil }) || encodeCompletion != false
            || encodeFailure?.outcomeUnknown != false || session.currentStatus.requiresTargetRestart {
            fail("a pre-write encoding rejection became an unknown target action")
        }
    }

    // A request refused because of an earlier unknown result locks the target
    // as usual, but the warning must not blame the refused request.
    do {
        var refused: Bool?
        session.send("refused-by-earlier", operation: "refused edit", completion: { refused = $0 })
        if !waitUntil(waitBudget, { refused != nil }) || refused != false || !session.currentStatus.requiresTargetRestart {
            fail("an earlier unknown result did not lock its target")
        }
        if session.currentStatus.unresolvedOutcome?.action?.key != "host.backend.operation.earlier" {
            fail("a refused request was blamed for an earlier result: \(session.currentStatus.errorText)")
        }
        session.targetLifetimeChanged()
        if session.currentStatus.requiresTargetRestart || session.currentStatus.unresolvedOutcome?.action != nil {
            fail("a replacement target kept an earlier action's warning")
        }
    }

    // A valid module unknown-outcome reply constrains its target and cancels
    // unsent work while keeping the healthy worker available for safe disk work.
    do {
        let workerGeneration = session.lifecycleID
        var unknownDone: Bool?
        var queuedDone: Bool?
        var queuedStarted = false
        actionReceiptApplied = false
        errorBeforeActionReceipt = false
        admittedDuringReply = false
        duringReplyStarted = false
        duringReplyDone = nil
        expectingActionReceipt = true
        session.send("unknown-reply", operation: "unknown", completion: { unknownDone = $0 })
        session.send("queued-after-unknown", operation: "must-not-run", coalesceKey: "unknown-queue",
            started: { queuedStarted = true }, completion: { queuedDone = $0 })
        if !waitUntil(waitBudget, { unknownDone != nil && queuedDone != nil }) {
            fail("unknown reply and its cancelled queue did not settle")
        }
        expectingActionReceipt = false
        if errorBeforeActionReceipt || !actionReceiptApplied {
            fail("unknown error was presented before its trustworthy action receipt")
        }
        if unknownDone != false || queuedDone != false || queuedStarted || !session.currentStatus.requiresTargetRestart {
            fail("a nonterminal module unknown-outcome reply let queued runtime work execute")
        }
        if !admittedDuringReply || duringReplyStarted || duringReplyDone != false {
            fail("work admitted by the first reply status escaped unknown-outcome cancellation")
        }
        let tainted = session.currentStatus
        if tainted.admissionIssue(for: fixtureSetEnabled, connected: false) != nil
            || tainted.admissionIssue(for: fixtureSetEnabled, connected: true)?.key
                != "host.backend.admission.targetRestartRequired"
            || tainted.admissionIssue(for: fixtureDiagnostics, connected: true) != nil {
            fail("admission disagreed with what an unknown outcome lets the session send")
        }
        var offlineDone: Bool?
        session.send(
            fixtureSetEnabled,
            connected: false,
            params: ["value": true],
            operation: "offline intent",
            completion: { offlineDone = $0 }
        )
        if !waitUntil(waitBudget, { offlineDone != nil }) || offlineDone != true || !session.currentStatus.requiresTargetRestart {
            fail("a detached durable edit was blocked or cleared target uncertainty")
        }
        if session.lifecycleID != workerGeneration || !session.currentStatus.backendAvailable {
            fail("a valid module unknown-outcome reply replaced its healthy worker")
        }
        var connectedDone: Bool?
        var connectedStarted = false
        session.send(
            fixtureSetEnabled,
            connected: true,
            params: ["value": false],
            operation: "connected intent",
            started: { connectedStarted = true },
            completion: { connectedDone = $0 }
        )
        if connectedDone != false || connectedStarted { fail("connected desired edit bypassed target uncertainty") }
        session.invalidateTargetObservation()
        if !session.currentStatus.requiresTargetRestart { fail("target absence released unknown runtime trust") }
        session.targetLifetimeChanged()
        if session.currentStatus.requiresTargetRestart { fail("a kernel-path target replacement after absence did not restore trust") }
    }

    // Trusted work admitted before a target change never reaches the old worker
    // from the queue. Target-independent work still completes across that boundary.
    do {
        var activeDone: Bool?
        var queuedDone: Bool?
        var queuedFailure: BackendFailure?
        var queuedStarted = false
        session.send("slow", operation: "old target", completion: { activeDone = $0 })
        session.send("stale-queued-target", operation: "stale target",
            started: { queuedStarted = true }, failed: { queuedFailure = $0 }, completion: { queuedDone = $0 })
        session.targetLifetimeChanged()
        if !waitUntil(waitBudget, { activeDone != nil && queuedDone != nil })
            || activeDone != true || queuedDone != false || queuedStarted
            || queuedFailure?.code != "backend_cancelled" || queuedFailure?.outcomeUnknown != false {
            fail("old target work was not cancelled before dispatch")
        }
        activeDone = nil
        queuedDone = nil
        session.send("slow", operation: "old target", completion: { activeDone = $0 })
        session.send("independent-across-target", operation: "settings", requiresTrustedTarget: false,
            completion: { queuedDone = $0 })
        session.targetLifetimeChanged()
        if !waitUntil(waitBudget, { activeDone != nil && queuedDone != nil })
            || activeDone != true || queuedDone != true {
            fail("target change cancelled independent settings work")
        }
    }

    // An already dispatched old-lifetime unknown result remains a receipt, while
    // it cannot constrain or keep reasserting an error on the replacement target.
    do {
        var oldDone: Bool?
        var oldReceipt: BackendReply?
        var freshDone: Bool?
        session.send("unknown-reply", operation: "old action", reply: { oldReceipt = $0 }, completion: { oldDone = $0 })
        session.targetLifetimeChanged()
        session.send("fresh-target-ping", operation: "new target", completion: { freshDone = $0 })
        if !waitUntil(waitBudget, { oldDone != nil }) || oldDone != false
            || oldReceipt?.failure?.outcomeUnknown != true || session.currentStatus.requiresTargetRestart {
            fail("old target result was lost or constrained the replacement")
        }
        if !waitUntil(waitBudget, { freshDone != nil }) || freshDone != true
            || session.currentStatus.requiresTargetRestart || session.currentStatus.errorCode != nil
            || session.currentStatus.unresolvedOutcome?.action != nil {
            fail("old target uncertainty leaked into a successful new target request")
        }
    }

    // Quit freezes recovery before finalization without cancelling an existing
    // write or dropping its completion. Subsequent restart requests are inert.
    do {
        var writeFinished: Bool? = nil
        session.send("slow-before-quit", operation: "write", completion: { writeFinished = $0 })
        session.beginTermination()
        let generation = session.lifecycleID
        session.restart()
        if !waitUntil(waitBudget, { writeFinished != nil }) || writeFinished != true {
            fail("quit freeze dropped the in-flight result")
        }
        if session.lifecycleID != generation { fail("quit freeze allowed a worker restart") }
    }

    // Durable intent belongs to the Host that owns the target. The command
    // contract, not the call site, stops a second Host's offline edit before the
    // worker, and admission reports the same reason.
    do {
        let nonOwner = TrainerBackendSession(
            client: BackendClient(process: BackendProcess(
                executableURL: URL(fileURLWithPath: ProcessInfo.processInfo.environment["MGT_DEV8_PYTHON"]!),
                argumentsPrefix: ["-u"], forceKillDelay: 0.10)),
            acquireTargetOwnership: { .occupied(ownerPID: nil) })
        try nonOwner.start(descriptor: descriptor, backendScriptURL: URL(fileURLWithPath: worker), applyPayload: { _ in },
            resetGameState: {}, log: { _ in })
        let status = nonOwner.currentStatus
        if status.targetOwnershipIssue?.key != "host.liveSession.occupied"
            || status.admissionIssue(for: fixtureSetEnabled, connected: false) != status.targetOwnershipIssue
            || status.admissionIssue(for: fixtureDiagnostics, connected: false) != nil {
            fail("a second Host was offered durable intent or refused a local read")
        }
        var nonOwnerDone: Bool?
        nonOwner.send(fixtureSetEnabled, connected: false, params: ["value": true],
            operation: "second Host intent", completion: { nonOwnerDone = $0 })
        if nonOwnerDone != false { fail("a second Host sent a durable intent") }
        nonOwner.stop()
    }

    // An exit already scheduled for recovery cannot resurrect a terminating context.
    let quitting = TrainerBackendSession(client: BackendClient(process: BackendProcess(
        executableURL: URL(fileURLWithPath: ProcessInfo.processInfo.environment["MGT_DEV8_PYTHON"]!), argumentsPrefix: ["-u"], forceKillDelay: 0.10)))
    quitting.observeStatus { _, state in
        if !state.backendAvailable && state.busy { quitting.beginTermination() }
    }
    try quitting.start(descriptor: descriptor, backendScriptURL: URL(fileURLWithPath: worker), applyPayload: { _ in },
        resetGameState: {}, log: { _ in })
    quitting.send("quit-crash", operation: "quit-crash")
    if !waitUntil(waitBudget, { !quitting.isStarted && !quitting.currentStatus.busy }) { fail("quit recovery did not settle") }
    let quitGeneration = quitting.lifecycleID
    quitting.restart()
    _ = waitUntil(0.5) { quitting.isStarted }
    if quitting.isStarted || quitting.lifecycleID != quitGeneration { fail("queued recovery restarted a terminating worker") }

    session.stop()
    _ = waitUntil(2.0) { !session.isStarted }

    // Sending after the worker is already unavailable has no termination event
    // left to own a recovery transition. It must settle as a terminal unavailable
    // failure instead of latching the Host in a recovering/busy presentation.
    do {
        var unavailableCompletion: Bool? = nil
        session.send(
            "ping-after-stop",
            operation: "ping",
            timeout: 1.0,
            completion: { unavailableCompletion = $0 }
        )
        if !waitUntil(1.0, { unavailableCompletion != nil }) || unavailableCompletion != false {
            fail("unavailable send must fail exactly once")
        }
        let unavailable = session.currentStatus
        if unavailable.backendAvailable { fail("stopped backend reported available after terminal send") }
        if unavailable.busy { fail("unavailable send latched busy without a recovery owner") }
        if unavailable.errorCode != "backend_unavailable" {
            fail("unavailable send lost stable error code: \(String(describing: unavailable.errorCode))")
        }
        if unavailable.error != "host.backend.error.unavailable" {
            fail("unavailable send lost Host presentation key: \(unavailable.error)")
        }
        if !unavailable.operation.key.isEmpty {
            fail("unavailable send retained a recovery operation: \(unavailable.operation.key)")
        }
        if unavailable.notice == "host.backend.notice.recovering" {
            fail("unavailable send advertised recovery with no scheduled transition")
        }
    }

    print("backend_session_recovery_ok")
}

// A trusted request lost with its worker fences its target. The restarted
// worker is asked once to prove that request's outcome; it is never resent.
// A completed transport with an unconfirmed business effect is not a broken
// target route. A real session and worker process can continue unrelated work;
// even a replacement Host must recognize the earlier action, not adopt a
// subsequent refusal's request ID.
@MainActor
private func checkTerminalUnknownAvailability(args: [String]) throws {
    if args.count != 3 { fail("expected worker and scratch paths") }
    let scratch = URL(fileURLWithPath: args[2], isDirectory: true)
    let descriptor = GameModuleDescriptor(id: "test", displayName: "", targetProcessName: "", targetBundleIdentifier: "",
                                          expectedHostProtocolVersion: 6, expectedModuleProtocolVersion: 5,
                                          supportsSaveManagement: false)
    var observations: [String] = []
    func makeSession() throws -> TrainerBackendSession {
        let client = BackendClient(process: BackendProcess(
            executableURL: URL(fileURLWithPath: ProcessInfo.processInfo.environment["MGT_DEV8_PYTHON"]!),
            argumentsPrefix: ["-u"], forceKillDelay: 0.10))
        let session = TrainerBackendSession(client: client)
        try session.start(descriptor: descriptor, recoversLostOutcomes: true,
                          backendScriptURL: URL(fileURLWithPath: args[1]), applyPayload: { payload in
                              if let observation = payload["observation"] as? String,
                                 payload["connected"] as? Bool == true, payload["pid"] as? Int == 4242 {
                                  observations.append(observation)
                              }
                          }, resetGameState: {}, log: { _ in }, targetPresence: { (true, 4242) })
        return session
    }
    func stop(_ session: TrainerBackendSession) {
        session.stop()
        if !waitUntil(waitBudget, { !session.isStarted }) { fail("terminal fixture Worker did not stop") }
    }
    func run(_ session: TrainerBackendSession, _ command: String, interaction: TrainerRequestInteraction = .barrier,
             trusted: Bool = true, success: Bool = true) -> BackendReply? {
        var done: Bool?
        var reply: BackendReply?
        var started = false
        session.send(command, operation: command, interaction: interaction, requiresTrustedTarget: trusted,
                     started: { started = true }, reply: { reply = $0 },
                     completion: { done = $0 })
        if !waitUntil(waitBudget, { done != nil }) || done != success || !started {
            fail("\(command): forwarding or disposition changed: \(session.currentStatus)")
        }
        return reply
    }
    var session = try makeSession()
    let terminal = run(session, "terminal-write", success: false)
    guard terminal?.failure?.outcomeUnknown == true, terminal?.failure?.completedUnconfirmed == true,
          !session.currentStatus.requiresTargetRestart, session.currentStatus.unresolvedOutcome != nil else {
        fail("a valid terminal receipt was not retained as unresolved business effect")
    }
    let recorded = try JSONSerialization.jsonObject(with: Data(contentsOf:
        scratch.appendingPathComponent("terminal-request.json"))) as! [String: Any]
    let original = recorded["id"] as! String

    func readAndEdit(_ session: TrainerBackendSession, reads: Int) {
        for _ in 0..<reads {
            let before = observations.count
            _ = run(session, "terminal-read", interaction: .observation)
            if observations.count != before + 1 || Set(observations).count != observations.count {
                fail("a read was answered without projecting a fresh target observation")
            }
        }
        _ = run(session, "terminal-independent", trusted: false)
        _ = run(session, "terminal-live-edit")
        if session.currentStatus.requiresTargetRestart || session.currentStatus.unresolvedOutcome == nil {
            fail("fresh observations and unrelated live operations did not restore availability")
        }
    }
    readAndEdit(session, reads: 3)
    let unavailable = run(session, "terminal-unavailable-read", interaction: .observation, success: false)
    guard unavailable?.failure?.outcomeUnknown != true, !session.currentStatus.requiresTargetRestart else {
        fail("an ordinary failed observation was converted into an unknown write")
    }

    // The same game's trusted read can lose its Worker without inventing an
    // unknown write. Merely being interaction:.observation is not authority
    // to assume the request is pure; this is the declared semantic flag.
    let generation = session.lifecycleID
    var lostRead: Bool?
    var readFailure: BackendFailure?
    session.send("terminal-read-exit", operation: "pure read", interaction: .observation,
                 pureObservation: true, requiresTrustedTarget: true,
                 failed: { readFailure = $0 }, completion: { lostRead = $0 })
    if !waitUntil(waitBudget * 2, { lostRead != nil && !session.currentStatus.busy
        && session.lifecycleID != generation && session.currentStatus.backendAvailable }) {
        fail("replacement Worker after a failed read never became available")
    }
    guard lostRead == false, readFailure?.outcomeUnknown == false,
          !session.currentStatus.requiresTargetRestart,
          session.currentStatus.unresolvedOutcome != nil else {
        fail("a lost pure observation fabricated a new mutation or lost earlier evidence")
    }
    func earlier(_ session: TrainerBackendSession) {
        let refusal = run(session, "terminal-earlier-refusal", success: false)
        guard refusal?.failure?.earlierAction == true,
              refusal?.failure?.earlierRequestID == original,
              !session.currentStatus.requiresTargetRestart else {
            fail("an earlier refusal became a new unknown write")
        }
        readAndEdit(session, reads: 1)
    }
    earlier(session)
    stop(session)
    // A new Core session has no in-memory request ID for the old operation.
    session = try makeSession()
    earlier(session)
    session.targetLifetimeChanged()
    guard !session.currentStatus.requiresTargetRestart, session.currentStatus.unresolvedOutcome == nil else {
        fail("verified target replacement kept the old operation's admission constraint")
    }
    // The new App sees an earlier physical unknown with no in-memory ID.
    // It must ask about the original action, not the Connect-like refusal.
    _ = run(session, "terminal-physical-write", success: false)
    guard session.currentStatus.requiresTargetRestart else { fail("unproven transport was released without proof") }
    stop(session)
    session = try makeSession()
    let earlierPhysical = run(session, "terminal-physical-earlier", success: false)
    let physicalRecord = try JSONSerialization.jsonObject(with: Data(contentsOf:
        scratch.appendingPathComponent("physical-request.json"))) as! [String: Any]
    guard earlierPhysical?.failure?.earlierRequestID == physicalRecord["id"] as? String else {
        fail("the fresh Host lost the original recovery identity")
    }
    if !waitUntil(waitBudget * 2, { !session.currentStatus.busy && !session.currentStatus.requiresTargetRestart }) {
        fail("the authenticated release of terminal unconfirmed receipt did not restore its route")
    }
    readAndEdit(session, reads: 1)
    stop(session)
    print("backend_terminal_unknown_availability_ok")
}

// Only a settled reply that echoes the same request ID, on the same target
// lifetime, lifts the fence.
@MainActor
private func checkOutcomeRecovery(args: [String]) throws {
    if args.count != 3 { fail("expected worker and scratch paths") }
    let scratch = URL(fileURLWithPath: args[2], isDirectory: true)
    let mode = scratch.appendingPathComponent("mode")
    let descriptor = GameModuleDescriptor(id: "test", displayName: "", targetProcessName: "", targetBundleIdentifier: "",
                                          expectedHostProtocolVersion: 6, expectedModuleProtocolVersion: 5,
                                          supportsSaveManagement: false)
    let session = TrainerBackendSession(client: BackendClient(process: BackendProcess(
        executableURL: URL(fileURLWithPath: ProcessInfo.processInfo.environment["MGT_DEV8_PYTHON"]!),
        argumentsPrefix: ["-u"], forceKillDelay: 0.10)))
    var hostLogs: [String] = []
    var recovered = 0
    try session.start(descriptor: descriptor, recoversLostOutcomes: true,
                      backendScriptURL: URL(fileURLWithPath: args[1]),
                      applyPayload: { _ in }, resetGameState: {}, log: { hostLogs.append($0) },
                      outcomeRecovered: {
                          if session.currentStatus.requiresTargetRestart { fail("recovery was reported before its fence lifted") }
                          recovered += 1
                      })

    func lose(_ name: String, recovery: String, before: (() -> Void)? = nil) {
        let logged = hostLogs.count
        var done: Bool?
        session.send("mutate-then-exit", params: ["case": name], operation: name, timeout: requestTimeout,
                     completion: { done = $0 })
        before?()
        let settled = waitUntil(waitBudget * 2) {
            done != nil && hostLogs.dropFirst(logged).contains { $0.hasPrefix("Outcome recovery") && $0.contains(recovery) }
                && session.currentStatus.backendAvailable && !session.currentStatus.busy
        }
        if !settled || done != false { fail("\(name): the lost request or its recovery did not settle: \(hostLogs)") }
    }
    /// Whether trusted work for the target was sent, and whether it succeeded.
    func trusted(_ name: String) -> (started: Bool, ok: Bool) {
        var done: Bool?
        var started = false
        session.send(name, operation: name, started: { started = true }, completion: { done = $0 })
        if !waitUntil(waitBudget, { done != nil }) { fail("\(name) did not settle") }
        return (started, done == true)
    }
    func fenced(_ name: String) {
        let status = session.currentStatus
        if !status.requiresTargetRestart || status.unresolvedOutcome == nil {
            fail("\(name): an unproven outcome released its target: \(status)")
        }
        let blocked = trusted("blocked-\(name)")
        if blocked.started || blocked.ok { fail("\(name): trusted work crossed an unproven outcome") }
        session.targetLifetimeChanged()
    }

    // The worker proves the lost request: the fence lifts with no target restart.
    try Data("settle".utf8).write(to: mode)
    lose("proven", recovery: "proved")
    if session.currentStatus.requiresTargetRestart || session.currentStatus.errorCode != nil
        || session.currentStatus.unresolvedOutcome?.action != nil {
        fail("a proven receipt did not lift its fence: \(session.currentStatus)")
    }
    let afterProven = trusted("after-proven")
    if !afterProven.started || !afterProven.ok { fail("trusted work stayed blocked after a proven receipt") }

    // A recovered native refusal clears the exact route without asserting
    // gameplay success, recording ambiguity, or replaying the original action.
    try Data("not-started".utf8).write(to: mode)
    lose("known-no-start", recovery: "did not start")
    guard !session.currentStatus.requiresTargetRestart, session.currentStatus.unresolvedOutcome == nil,
          session.currentStatus.errorCode == nil else { fail("a proven no-start remained an unknown mutation") }
    let afterRefused = trusted("after-known-no-start")
    if !afterRefused.started || !afterRefused.ok { fail("known refusal blocked subsequent trusted work") }

    // Even an exact request ID needs a typed disposition and independent scope.
    for modeName in ["contradictory", "integer", "incomplete", "missing-scope", "wrong-scope"] {
        try Data(modeName.utf8).write(to: mode)
        lose(modeName, recovery: "did not prove")
        fenced(modeName)
    }

    // A settled reply for another request ID, or no proof, keeps the fence.
    try Data("other-request".utf8).write(to: mode)
    lose("other", recovery: "did not prove")
    fenced("other")
    try Data("refuse".utf8).write(to: mode)
    lose("refused", recovery: "did not prove")
    fenced("refused")

    // A worker still waiting for the game is asked again, briefly, for the same request.
    try Data("waiting-once".utf8).write(to: mode)
    lose("waiting", recovery: "proved")
    if session.currentStatus.requiresTargetRestart { fail("a retried proof did not lift its fence") }

    // A new target lifetime clears the fence by itself; a late proof for the old one lifts nothing.
    try Data("hold".utf8).write(to: mode)
    let holding = scratch.appendingPathComponent("holding")
    let beforeReplacement = hostLogs.count
    lose("replaced", recovery: "ended after the target changed") {
        if !waitUntil(waitBudget * 2, { FileManager.default.fileExists(atPath: holding.path) }) {
            fail("the recovery request never reached the worker")
        }
        if !session.currentStatus.requiresTargetRestart { fail("the fence lifted before any proof") }
        session.targetLifetimeChanged()
        if session.currentStatus.requiresTargetRestart || session.currentStatus.errorCode != nil {
            fail("a new target lifetime did not clear the fence: \(session.currentStatus)")
        }
        try? Data().write(to: scratch.appendingPathComponent("release"))
    }
    if hostLogs.dropFirst(beforeReplacement).contains(where: { $0.contains("proved request") }) {
        fail("a late proof was applied to the replacement target")
    }
    let fresh = trusted("fresh-target")
    if !fresh.started || !fresh.ok { fail("the replacement target stayed blocked") }

    // A worker lost while answering keeps the fence, and its replacement is not asked again.
    try Data("crash".utf8).write(to: mode)
    lose("crashed", recovery: "was lost with the worker")
    fenced("crashed")
    if recovered != 2 { fail("only the proven and retried outcomes are recovered, not \(recovered)") }

    session.stop()
    _ = waitUntil(2.0) { !session.isStarted }
    print("backend_outcome_recovery_ok")
}

// A module that does not declare outcome recovery is never asked: its lost
// request keeps the target fenced until the target restarts, exactly as before,
// and its restarted worker gets no extra round trip.
@MainActor
private func checkOutcomeRecoveryUnsupported(args: [String]) throws {
    if args.count != 3 { fail("expected worker and scratch paths") }
    let scratch = URL(fileURLWithPath: args[2], isDirectory: true)
    // The worker would settle the request if it were asked.
    try Data("settle".utf8).write(to: scratch.appendingPathComponent("mode"))
    let descriptor = GameModuleDescriptor(id: "test", displayName: "", targetProcessName: "", targetBundleIdentifier: "",
                                          expectedHostProtocolVersion: 6, expectedModuleProtocolVersion: 5,
                                          supportsSaveManagement: false)
    let session = TrainerBackendSession(client: BackendClient(process: BackendProcess(
        executableURL: URL(fileURLWithPath: ProcessInfo.processInfo.environment["MGT_DEV8_PYTHON"]!),
        argumentsPrefix: ["-u"], forceKillDelay: 0.10)))
    var hostLogs: [String] = []
    try session.start(descriptor: descriptor, backendScriptURL: URL(fileURLWithPath: args[1]),
                      applyPayload: { _ in }, resetGameState: {}, log: { hostLogs.append($0) })

    var lost: Bool?
    session.send("mutate-then-exit", params: ["case": "unsupported"], operation: "unsupported",
                 timeout: requestTimeout, completion: { lost = $0 })
    let restarted = waitUntil(waitBudget * 2) {
        lost != nil && session.currentStatus.backendAvailable && !session.currentStatus.busy
    }
    if !restarted || lost != false { fail("the lost request or the worker restart did not settle: \(hostLogs)") }
    // The client is serial: once this untrusted probe answers, any recovery
    // request queued at the restart would already have been sent.
    var probed: Bool?
    session.send("probe", operation: "probe", requiresTrustedTarget: false, completion: { probed = $0 })
    if !waitUntil(waitBudget, { probed != nil }) || probed != true { fail("the untrusted probe did not answer") }
    if hostLogs.contains(where: { $0.hasPrefix("Outcome recovery") }) {
        fail("a module without outcome recovery was asked to recover: \(hostLogs)")
    }
    let status = session.currentStatus
    if !status.requiresTargetRestart || status.unresolvedOutcome == nil {
        fail("an unknown outcome released its target without recovery: \(status)")
    }
    var blockedStarted = false
    var blocked: Bool?
    session.send("blocked-unsupported", operation: "blocked-unsupported", started: { blockedStarted = true },
                 completion: { blocked = $0 })
    if !waitUntil(waitBudget, { blocked != nil }) || blockedStarted || blocked != false {
        fail("trusted work crossed an unknown outcome")
    }
    session.stop()
    _ = waitUntil(2.0) { !session.isStarted }
    print("backend_outcome_recovery_unsupported_ok")
}

@MainActor
private func checkLifecycleEvents(args: [String]) throws {
    let client = BackendClient(process: BackendProcess(executableURL: URL(fileURLWithPath: args[1]),
        argumentsPrefix: ["-u"], forceKillDelay: 0.1))
    let session = TrainerBackendSession(client: client)
    let source = TrainerWorkerLifecycleSource(session: session)
    var signals: [BackendLifecycleSignal] = []
    var applied: [[String: Any]] = []
    var oldSignalWhileBusy = false
    var newSignalWhileBusy = false
    source.onEvent = { signal in
        signals.append(signal)
        if signal == .roomLoaded { oldSignalWhileBusy = session.currentStatus.busy }
        if signal == .runtimeReady { newSignalWhileBusy = session.currentStatus.busy }
    }
    source.targetLifetimeChanged(running: true, pid: 42)
    try session.start(descriptor: GameModuleDescriptor(id: "test", displayName: "", targetProcessName: "", targetBundleIdentifier: "",
        expectedHostProtocolVersion: 6,
        expectedModuleProtocolVersion: 5, supportsSaveManagement: false), backendScriptURL: URL(fileURLWithPath: args[2]),
        applyPayload: { applied.append($0) }, resetGameState: {}, log: { _ in })
    var heldDone: Bool?
    session.send("held", operation: "held", requiresTrustedTarget: false, completion: { heldDone = $0 })
    guard waitUntil(waitBudget, { signals == [.runtimeReset, .roomLoaded] }),
          oldSignalWhileBusy, source.canObserveLifecycle == true, heldDone == nil else {
        fail("initial asynchronous lifecycle did not preserve the outstanding receipt")
    }
    // The new private record must be written while the serial business
    // request still owns the only reply slot, and old token events are stale.
    source.targetLifetimeChanged(running: true, pid: 43)
    guard waitUntil(waitBudget, { heldDone != nil }), heldDone == true,
          signals == [.runtimeReset, .roomLoaded, .runtimeReset, .runtimeReady],
          newSignalWhileBusy, source.canObserveLifecycle == true,
          applied.count == 1, applied[0]["business"] as? Bool == true else {
        fail("stale/duplicate lifecycle hint settled a receipt or crossed target ownership: \(signals)")
    }
    var gapDone: Bool?
    session.send("gap", operation: "gap", requiresTrustedTarget: false, completion: { gapDone = $0 })
    guard waitUntil(waitBudget, { gapDone != nil }), gapDone == false,
          signals.count == 4, applied.count == 1 else { fail("discontinuous lifecycle sequence granted readiness") }
    // That ended the Worker. The recovered one observes the same target
    // without waiting for a business request.
    guard waitUntil(waitBudget, { signals.count == 5 && source.canObserveLifecycle == true }), signals.last == .runtimeReset else {
        fail("a recovered Worker did not observe the subscribed target")
    }
    // A request sent while that greeting is still unanswered waits as busy work.
    session.restart()
    guard waitUntil(waitBudget, { session.currentStatus.notice == "host.backend.notice.restarted" }) else {
        fail("the Worker with a subscription did not restart")
    }
    var pingDone: Bool?
    session.send("ping", operation: "ping", requiresTrustedTarget: false, completion: { pingDone = $0 })
    guard session.currentStatus.busy, waitUntil(waitBudget, { pingDone != nil }), pingDone == true,
          signals.count == 6, !session.currentStatus.busy else {
        fail("a request behind the restarted Worker's greeting lost its admission")
    }
    source.stop()
    // Process-scoped sources have no shared log history to recover. Preserve
    // the known PID on discovery and replacement even while running; the
    // Worker must be able to match its installed socket's exact process.
    let processSource = TrainerWorkerLifecycleSource(session: session, preserveTargetPID: true)
    processSource.targetLifetimeChanged(running: true, pid: nil)
    for pid in [Int32(43), Int32(44)] {
        processSource.targetLifetimeChanged(running: true, pid: pid)
        var checked: Bool?
        session.send("ping", operation: "ping", requiresTrustedTarget: false, completion: { checked = $0 })
        guard waitUntil(waitBudget, { checked != nil }), checked == true else {
            fail("process-scoped lifecycle subscription interrupted its next request")
        }
    }
    processSource.stop()
    session.stop()
    _ = waitUntil(waitBudget, { !session.isStarted })

    let unsubscribed = TrainerBackendSession(client: BackendClient(process: BackendProcess(
        executableURL: URL(fileURLWithPath: args[1]), argumentsPrefix: ["-u"], forceKillDelay: 0.1)))
    try unsubscribed.start(descriptor: GameModuleDescriptor(id: "test", displayName: "", targetProcessName: "", targetBundleIdentifier: "",
        expectedHostProtocolVersion: 6,
        expectedModuleProtocolVersion: 5, supportsSaveManagement: false), backendScriptURL: URL(fileURLWithPath: args[2]),
        applyPayload: { _ in }, resetGameState: {}, log: { _ in })
    unsubscribed.send("crash", operation: "crash", requiresTrustedTarget: false)
    guard waitUntil(waitBudget, { unsubscribed.currentStatus.notice == "host.backend.notice.recovered" }) else {
        fail("the Worker without a subscription did not recover")
    }
    RunLoop.current.run(until: Date().addingTimeInterval(0.5))
    unsubscribed.stop()
    _ = waitUntil(waitBudget, { !unsubscribed.isStarted })
    print("backend_lifecycle_event_admission_ok")
}

@MainActor
private func checkCommandAdmission(args: [String]) throws {
    if args.count != 4 { fail("expected python + worker + pack.json") }
    let table = try TrainerCommandAdmissionTable(packCommands: [
        TrainerCommandRule(
            name: "ping",
            timeoutSeconds: 6.0,
            requiresTrustedTarget: false,
            requiresTargetOwnership: false,
            supportsOfflineIntent: false
        ),
        TrainerCommandRule(
            name: "trusted_owned",
            timeoutSeconds: 6.0,
            requiresTrustedTarget: true,
            requiresTargetOwnership: true,
            supportsOfflineIntent: false
        ),
        TrainerCommandRule(
            name: "offline_intent",
            timeoutSeconds: 6.0,
            requiresTrustedTarget: true,
            requiresTargetOwnership: true,
            supportsOfflineIntent: true
        ),
    ])

    let availableAdmission = TrainerBackendAdmission(
        backendAvailable: true,
        protocolCompatible: true,
        requiresTargetRestart: false,
        targetOwnershipIssue: nil
    )
    guard availableAdmission.issue(forCommandName: "undeclared_cmd", using: table, connected: true)?.key
            == "host.backend.error.invalidRequest" else {
        fail("undeclared command did not fail closed with invalidRequest")
    }
    let ownershipIssue = TrainerTextToken(key: "host.backend.error.targetOccupied")
    let occupiedAdmission = TrainerBackendAdmission(
        backendAvailable: true,
        protocolCompatible: true,
        requiresTargetRestart: false,
        targetOwnershipIssue: ownershipIssue
    )
    guard occupiedAdmission.issue(forCommandName: "trusted_owned", using: table, connected: false) == ownershipIssue,
          occupiedAdmission.issue(forCommandName: "offline_intent", using: table, connected: false) == ownershipIssue,
          occupiedAdmission.issue(forCommandName: "ping", using: table, connected: false) == nil else {
        fail("TrainerBackendAdmission did not enforce targetOwnershipIssue selectively")
    }
    let restartAdmission = TrainerBackendAdmission(
        backendAvailable: true,
        protocolCompatible: true,
        requiresTargetRestart: true,
        targetOwnershipIssue: nil
    )
    guard restartAdmission.issue(forCommandName: "trusted_owned", using: table, connected: false)?.key
            == "host.backend.admission.targetRestartRequired",
          restartAdmission.issue(forCommandName: "offline_intent", using: table, connected: true)?.key
            == "host.backend.admission.targetRestartRequired",
          restartAdmission.issue(forCommandName: "offline_intent", using: table, connected: false) == nil else {
        fail("TrainerBackendAdmission did not enforce requiresTargetRestart / supportsOfflineIntent")
    }

    let process = BackendProcess(
        executableURL: URL(fileURLWithPath: args[1]),
        argumentsPrefix: ["-u", args[2]],
        forceKillDelay: 0.10
    )
    let session = TrainerBackendSession(client: BackendClient(process: process))
    let descriptor = GameModuleDescriptor(
        id: "test",
        displayName: "", targetProcessName: "", targetBundleIdentifier: "",
        expectedHostProtocolVersion: 6,
        expectedModuleProtocolVersion: 5, supportsSaveManagement: false
    )
    try session.start(
        descriptor: descriptor,
        backendScriptURL: URL(fileURLWithPath: args[3]),
        applyPayload: { _ in },
        resetGameState: {},
        log: { _ in }
    )

    var pingDone: Bool?
    session.send(commandName: "ping", using: table, connected: false, operation: "ping", completion: { pingDone = $0 })
    guard waitUntil(waitBudget, { pingDone != nil }), pingDone == true,
          session.currentStatus.backendAvailable else {
        fail("declared ping command failed to start session via pack.json")
    }

    guard session.currentStatus.admissionIssue(forCommandName: "undeclared_cmd", using: table, connected: true)?.key
            == "host.backend.error.invalidRequest",
          session.currentStatus.admissionIssue(forCommandName: "trusted_owned", using: table, connected: true) == nil else {
        fail("TrainerBackendStatus.admissionIssue did not match live session state")
    }

    var undeclaredStarted = false
    var undeclaredFailure: BackendFailure?
    var undeclaredDone: Bool?
    session.send(
        commandName: "undeclared_cmd",
        using: table,
        connected: true,
        operation: "undeclared",
        started: { undeclaredStarted = true },
        failed: { undeclaredFailure = $0 },
        completion: { undeclaredDone = $0 }
    )
    guard undeclaredDone == false, !undeclaredStarted,
          undeclaredFailure?.code == "invalid_request",
          undeclaredFailure?.presentation == "host.backend.error.invalidRequest" else {
        fail("undeclared command was not rejected fail-closed before dispatch: \(String(describing: undeclaredFailure))")
    }

    // The raw internal transport boundary must also refuse unsafe timeouts
    // rather than trap or silently substitute a different deadline.
    for invalidTimeout in [0.0, 1e-12, 86_400.1, 1e30, Double.nan, Double.infinity] {
        var started = false
        var done: Bool?
        var failure: BackendFailure?
        session.send("bad_timeout", operation: "unsafe timeout", timeout: invalidTimeout,
                     requiresTrustedTarget: false, started: { started = true },
                     failed: { failure = $0 }, completion: { done = $0 })
        guard done == false, !started, failure?.code == "invalid_request", failure?.outcomeUnknown == false else {
            fail("unsafe timeout was not refused before dispatch")
        }
    }
    session.requireTargetRestart()
    guard session.currentStatus.requiresTargetRestart,
          session.currentStatus.admissionIssue(forCommandName: "trusted_owned", using: table, connected: false)?.key
            == "host.backend.admission.targetRestartRequired",
          session.currentStatus.admissionIssue(forCommandName: "offline_intent", using: table, connected: true)?.key
            == "host.backend.admission.targetRestartRequired",
          session.currentStatus.admissionIssue(forCommandName: "offline_intent", using: table, connected: false) == nil else {
        fail("TrainerBackendStatus.admissionIssue did not track requiresTargetRestart and offline intent")
    }

    var blockedStarted = false
    var blockedFailure: BackendFailure?
    var blockedDone: Bool?
    session.send(
        commandName: "trusted_owned",
        using: table,
        connected: false,
        operation: "trusted_owned",
        started: { blockedStarted = true },
        failed: { blockedFailure = $0 },
        completion: { blockedDone = $0 }
    )
    guard blockedDone == false, !blockedStarted, blockedFailure?.code == "backend_cancelled" else {
        fail("trusted command crossed requiresTargetRestart gate")
    }

    var offlineDone: Bool?
    session.send(
        commandName: "offline_intent",
        using: table,
        connected: false,
        operation: "offline_intent",
        completion: { offlineDone = $0 }
    )
    guard waitUntil(waitBudget, { offlineDone != nil }), offlineDone == true else {
        fail("offline_intent command did not execute while disconnected")
    }

    // A live second Host cannot submit the same otherwise valid offline
    // intent while ownership is occupied. The Python fixture also checks the
    // complete business-command log, so a false completion cannot hide dispatch.
    let nonOwner = TrainerBackendSession(client: BackendClient(process: BackendProcess(
        executableURL: URL(fileURLWithPath: args[1]), argumentsPrefix: ["-u", args[2]], forceKillDelay: 0.10)),
        acquireTargetOwnership: { .occupied(ownerPID: nil) })
    try nonOwner.start(descriptor: descriptor, backendScriptURL: URL(fileURLWithPath: args[3]),
                       applyPayload: { _ in }, resetGameState: {}, log: { _ in })
    guard waitUntil(waitBudget, { nonOwner.currentStatus.backendAvailable }),
          nonOwner.currentStatus.targetOwnershipIssue?.key == "host.liveSession.occupied",
          nonOwner.currentStatus.admissionIssue(forCommandName: "offline_intent", using: table, connected: false) == nonOwner.currentStatus.targetOwnershipIssue else {
        fail("occupied Host was offered offline intent")
    }
    var occupiedStarted = false
    var occupiedDone: Bool?
    var occupiedFailure: BackendFailure?
    nonOwner.send(commandName: "offline_intent", using: table, connected: false, operation: "occupied offline intent",
                  started: { occupiedStarted = true }, failed: { occupiedFailure = $0 }, completion: { occupiedDone = $0 })
    guard occupiedDone == false, !occupiedStarted, occupiedFailure?.code == "target_ownership_unavailable",
          occupiedFailure?.outcomeUnknown == false else {
        fail("occupied Host dispatched offline intent")
    }
    nonOwner.stop()
    _ = waitUntil(2.0) { !nonOwner.isStarted }
    session.stop()
    _ = waitUntil(2.0) { !session.isStarted }
    print("backend_command_admission_ok")
}

@main
struct BackendHostLifecycle {
    @MainActor
    static func main() throws {
        let command = CommandLine.arguments
        // The session test installs a copy as a disposable native Worker.
        if command.count == 4 && command[2] == "--game" && command[3] == "test" {
            try checkSessionRecovery(args: command)
            return
        }
        precondition(command.count >= 2, "expected a Host lifecycle case")
        let args = [command[0]] + command.dropFirst(2)
        switch command[1] {
        case "ownership":
            let acquired = try TrainerTargetOwnership.acquire(
                directory: URL(fileURLWithPath: args[1]), processName: "Fixture", bundleIdentifier: args[2])
            switch acquired {
            case .occupied(let pid):
                print("occupied:\(pid ?? -1)")
            case .acquired(let lease):
                print("acquired")
                fflush(stdout)
                if args.count == 4 { withExtendedLifetime(lease) { _ = readLine() } }
            }
        case "reply":
            try checkReplyCallbacks(args: args)
        case "lifecycle-events":
            try checkLifecycleEvents(args: args)
        case "session":
            try checkSessionRecovery(args: args)
        case "terminal-unknown":
            try checkTerminalUnknownAvailability(args: args)
        case "outcome":
            try checkOutcomeRecovery(args: args)
        case "outcome-unsupported":
            try checkOutcomeRecoveryUnsupported(args: args)
        case "command-admission":
            try checkCommandAdmission(args: args)
        default:
            fail("unknown Host lifecycle case")
        }
    }
}
