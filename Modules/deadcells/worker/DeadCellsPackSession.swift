import Foundation

/// A production pack uses the existing Direct controller and durable settings,
/// but owns the coordination that previously lived in the built-in SwiftUI page.
final class DeadCellsPackSession {
    typealias Fields = [String: Any]
    private var live: Fields?
    private var metricPreEntry: Fields?
    private var detached = false
    private var descriptions: [String: [String: String]] = [:]
    private var loadedDescriptions = false
    private var statusKey: String?
    /// The game process that will not answer again, and why. Only a restart of the game helps.
    private var refusal: (pid: Int32, failure: WorkerFailure)?
    /// The failure of this request retired an observation or prevented cleanup.
    private var endedWait: WorkerFailure?
    private var unresolved: [DeadCellsUnresolvedEffect] = []
    private let loadDescriptions: () throws -> [String: [String: String]]

    init(loadDescriptions: @escaping () throws -> [String: [String: String]]) { self.loadDescriptions = loadDescriptions }

    private var ready: Bool { !detached && live?["phase"] as? String == "ready" }
    private var waiting: Bool { !detached && live?["phase"] as? String == "waiting" }

    private func workbench(_ prefs: DeadCellsPreferences) -> DeadCellsPackWorkbench {
        DeadCellsPackWorkbench(live: detached ? nil : live, desired: prefs.desired,
                               waiting: waiting || (ready && prefs.preferencesPending),
                               descriptions: descriptions, statusKey: statusKey, preEntry: metricPreEntry)
    }

    /// Keep the native wardrobe witness and the catalogue choices together, as
    /// the built-in model did. The presenter omits unchanged large choice lists.
    private func observe(_ reply: WorkerReply) {
        guard var next = reply.payload["live"] as? Fields else { return }
        let phase = next["phase"] as? String
        refusal = nil
        let oldOwner = live?["pid"] as? Int == next["pid"] as? Int && live?["runId"] as? Int == next["runId"] as? Int
        if phase == "ready", oldOwner, let former = live,
           (former["permanentRunes"] as? Fields)?["profileGeneration"] as? Int == (next["permanentRunes"] as? Fields)?["profileGeneration"] as? Int,
           let witness = next["wardrobeWitness"] as? Fields, let prior = former["wardrobeWitness"] as? Fields,
           witness["generation"] as? Int == prior["generation"] as? Int,
           witness["outfitID"] as? String == prior["outfitID"] as? String,
           witness["headID"] as? String == prior["headID"] as? String {
            for key in ["outfitSelection", "headSelection"] where next[key] == nil { next[key] = former[key] }
        }
        live = next
        metricPreEntry = next["metricPreEntry"] as? Fields
        if phase == "stopped" { detached = false }
        statusKey = phase == "waiting" ? "deadcells.status.waiting" : nil
        if phase == "ready", !loadedDescriptions {
            // A missing optional game description does not make live controls unavailable.
            if let read = try? loadDescriptions() {
                descriptions = read
                loadedDescriptions = !read.isEmpty
            }
        }
    }

    private func report(_ prefs: DeadCellsPreferences, extra: Fields = [:], scope: BackendTargetScope? = nil,
                        confirming control: String? = nil) -> WorkerReply {
        let page = workbench(prefs)
        var payload = extra, state = page.report
        if let control {
            // Core checks a setting against its reading. One that waits for a weapon has no effect to check yet.
            let dormant = (state["controls"] as? [String: Fields])?[control]?["dormant"] != nil
            if control == "gameSpeed" && !ready {
                state["shortcutFeedback"] = "deferred"
            } else if !DeadCellsPackWorkbench.settings.contains(where: { $0.id == control }) {
                state["shortcutFeedback"] = "completed"
            } else if dormant {
                state["shortcutFeedback"] = "deferred"
            }
        }
        var issues: [Fields] = unresolved.isEmpty ? [] : [
            ["id": "runtime.unconfirmed", "text": ["key": "host.status.outcomeUnresolved"]]
        ]
        if let refusal {
            issues.append(["id": "runtime", "text": ["key": refusal.failure.presentation]])
        }
        if !issues.isEmpty { state["currentIssues"] = issues }
        if let endedWait {
            // Core shows the page of a failed request only with a warning.
            state["notice"] = ["text": ["key": endedWait.presentation], "tone": "warning"] as Fields
            if endedWait.code == "effects_unconfirmed" { state["shortcutFeedback"] = "unconfirmed" }
        }
        payload["workbench"] = state
        let target = scope ?? (page.pid.map { .process($0) } ?? .observation)
        return WorkerReply(payload, scope: target)
    }

    /// A profile load records desired settings before applying them. If the
    /// game is ready, the next admitted connect applies the acknowledged plan
    /// rather than pretending the desired value was observed.
    func loadedProfile(_ reply: WorkerReply, prefs: DeadCellsPreferences) -> WorkerReply {
        return report(prefs, extra: reply.payload, scope: ready ? nil : .independent)
    }

    func errorState(_ reply: WorkerReply?, prefs: DeadCellsPreferences) -> WorkerErrorObservation? {
        guard let reply, !detached else { return endedWait == nil ? nil : report(prefs, scope: detached ? .independent : nil).errorObservation }
        // A known unusable route is not a new observation. The controller's
        // retired snapshot cannot erase the same-process refusal and revive
        // a waiting/read loop. Passive status still checks whether that
        // process exists; a later real Connect may observe a new owner.
        if let failure = endedWait, failure.code == "restart_required", !failure.outcomeUnknown {
            let reported = (reply.payload["live"] as? Fields)?["pid"] as? Int
            let previous = live?["pid"] as? Int
            if let pid = refusal?.pid ?? (reported ?? previous).flatMap({ Int32(exactly: $0) }) {
                refusal = (pid, failure)
                live = nil; statusKey = nil
                return report(prefs, scope: .process(Int(pid))).errorObservation
            }
        }
        if live == nil, let failure = endedWait, failure.outcomeUnknown, !failure.completedUnconfirmed {
            // A genuine unresolved execution ended the wait without an
            // observable route. Retain that retirement; only completed
            // uncertainty can keep an unavailable live report for rereading.
            return report(prefs, scope: .init(evidence: reply.target)).errorObservation
        }
        observe(reply)
        return report(prefs, scope: .init(evidence: reply.target)).errorObservation
    }

    private func refreshUnresolved(_ controller: DeadCellsLiveController?) throws {
        if let controller { unresolved = try controller.unresolvedEffects() }
    }

    private func send(_ controller: DeadCellsLiveController?, _ command: String, _ params: Fields,
                      requestID: String, prefs: inout DeadCellsPreferences) throws -> WorkerReply {
        guard let controller else { throw WorkerFailure("not_connected", "deadcells.status.connectionUnavailable") }
        do {
            let reply = try controller.dispatch(command, params: params, requestID: requestID, preferences: &prefs)
            observe(reply)
            return reply
        } catch let failure as WorkerFailure where failure.outcomeUnknown || failure.earlierAction
                || ["not_connected", "observation_unavailable", "restart_required", "runtime_not_ready"].contains(failure.code)
                || (["live_state", "live_observe"].contains(command) && failure.code == "incompatible") {
            // stateForError carries a retired (never live) snapshot for the
            // failed operation. Do not leave a previously ready page active.
            endedWait = failure
            metricPreEntry = nil
            if failure.outcomeUnknown || failure.earlierAction {
                // Keep the initiating failure if the persistent evidence is
                // currently unreadable; a later refresh may diagnose storage.
                if let effects = try? controller.unresolvedEffects() { unresolved = effects }
            }
            throw failure
        }
    }

    private func releaseLocal(_ controller: DeadCellsLiveController?) {
        controller?.close()
        live = nil; detached = true; metricPreEntry = nil
        statusKey = "deadcells.status.connectionUnavailable"
    }

    private func cleanupWarning(_ key: String) -> WorkerFailure {
        WorkerFailure("effects_unconfirmed", key)
    }

    private func ensureEmpty(_ params: Fields) throws {
        guard params.isEmpty else { throw DeadCellsPreferences.invalid }
    }

    private func observeGame(_ controller: DeadCellsLiveController?, attaching: Bool, requestID: String,
                             prefs: inout DeadCellsPreferences) throws -> WorkerReply {
        guard controller != nil else { live = nil; detached = false; return report(prefs) }
        let reply: WorkerReply
        do {
            reply = try send(controller, attaching ? "live_state" : "live_observe", [:], requestID: requestID, prefs: &prefs)
        } catch let failure as WorkerFailure where waiting && (failure.outcomeUnknown || failure.code == "restart_required") {
            // A page that still waits would ask this process again at every signal.
            // Core itself keeps the reason of an unknown outcome.
            if !failure.outcomeUnknown, let pid = (live?["pid"] as? Int).flatMap(Int32.init(exactly:)) { refusal = (pid, failure) }
            live = nil; statusKey = nil; endedWait = failure
            throw failure
        }
        // Attaching has performed a fresh, verified observation. Apply only
        // acknowledged durable settings to this exact run through the existing
        // journaled preference command; a failed apply remains unknown.
        if ready, prefs.preferencesPending,
           let pid = live?["pid"] as? Int, let runID = live?["runId"] as? Int {
            if unresolved.contains(where: \.affectsPreferences) {
                // A replacement Worker may restore the old desired plan,
                // but it must not automatically repeat one that might have
                // executed. Fresh explicit controls remain available.
                prefs.markPending(false)
            } else if attaching {
                _ = try send(controller, "live_apply_preferences", ["pid": pid, "runId": runID],
                             requestID: requestID, prefs: &prefs)
            }
        }
        return report(prefs, scope: .init(evidence: reply.target))
    }

    func perform(_ request: WorkerInvocation, controller: DeadCellsLiveController?,
                 prefs: inout DeadCellsPreferences) throws -> WorkerReply {
        let params = request.moduleParameters()
        endedWait = nil
        switch request.command {
        case "pack_status":
            try ensureEmpty(params)
            try refreshUnresolved(controller)
            if let refusal, controller?.runs(refusal.pid) != true { self.refusal = nil }
            if !detached, live != nil { return try observeGame(controller, attaching: false, requestID: request.id, prefs: &prefs) }
            metricPreEntry = unresolved.isEmpty ? controller?.detachedMetricGrant() : nil
            return report(prefs)
        case "pack_connect":
            try ensureEmpty(params)
            try refreshUnresolved(controller)
            if detached { live = nil }
            detached = false; statusKey = nil; refusal = nil
            return try observeGame(controller, attaching: true, requestID: request.id, prefs: &prefs)
        case "pack_launch":
            try ensureEmpty(params)
            let reply = try send(controller, "live_launch", [:], requestID: request.id, prefs: &prefs)
            return report(prefs, scope: .init(evidence: reply.target))
        case "pack_disconnect", "pack_quit":
            try ensureEmpty(params)
            let priorPID = live?["pid"] as? Int
            if ready && (request.command != "pack_quit" || workbench(prefs).hasActiveEffects) {
                do {
                    _ = try send(controller, "live_disable", [:], requestID: request.id, prefs: &prefs)
                    // Local release is still possible when the game did not
                    // confirm cleanup. Never report that it did.
                    if !workbench(prefs).effectsCleared {
                        endedWait = cleanupWarning("host.backend.error.effectsUnconfirmed")
                    }
                } catch {
                    releaseLocal(controller)
                    endedWait = cleanupWarning("host.backend.error.effectsUnconfirmed")
                    throw error
                }
            } else if priorPID != nil && !ready {
                endedWait = cleanupWarning("host.backend.error.effectsUnconfirmed")
            }
            releaseLocal(controller)
            return report(prefs, scope: priorPID.map { .process($0) } ?? .observation)
        case "pack_local_disconnect":
            try ensureEmpty(params)
            releaseLocal(controller)
            endedWait = cleanupWarning("host.backend.error.effectsUnconfirmed")
            return report(prefs, scope: .independent)
        case "pack_disable_all":
            try ensureEmpty(params)
            // Cancel the future enable plan even if the live cleanup fails.
            prefs.resetDesired()
            metricPreEntry = nil
            guard ready else {
                endedWait = cleanupWarning("host.backend.error.intentClearedEffectsUnconfirmed")
                return report(prefs, scope: .independent)
            }
            do {
                _ = try send(controller, "live_disable", ["resetDesired": true], requestID: request.id, prefs: &prefs)
            } catch {
                endedWait = cleanupWarning("host.backend.error.intentClearedEffectsUnconfirmed")
                throw error
            }
            if !workbench(prefs).effectsCleared {
                endedWait = cleanupWarning("host.backend.error.intentClearedEffectsUnconfirmed")
                return report(prefs)
            }
            return report(prefs, confirming: "disableAll")
        case "pack_local_disable_all":
            try ensureEmpty(params)
            prefs.resetDesired()
            controller?.invalidateObservation()
            metricPreEntry = nil
            if let old = live {
                var retired: Fields = ["phase": "unavailable", "rows": []]
                retired["pid"] = old["pid"]
                live = retired
            }
            endedWait = cleanupWarning("host.backend.error.intentClearedEffectsUnconfirmed")
            return report(prefs, scope: .independent)
        case "pack_reset_desired":
            try ensureEmpty(params)
            guard !ready else { throw DeadCellsPreferences.invalid }
            if !unresolved.isEmpty || live?["phase"] as? String == "unavailable" {
                prefs.resetDesired()
                endedWait = cleanupWarning("host.backend.error.intentClearedEffectsUnconfirmed")
            } else { _ = prefs.commit(DeadCellsPreferences.defaults) }
            return report(prefs, scope: .independent)
        case "pack_restore":
            guard !ready else { throw DeadCellsPreferences.invalid }
            _ = try prefs.restore(params)
            return report(prefs, scope: .independent)
        case "pack_set_desired":
            guard !ready, params.count == 2, let id = params["control"] as? String,
                  let value = params["value"] else { throw DeadCellsPreferences.invalid }
            let key: String
            if let setting = DeadCellsPackWorkbench.settings.first(where: { $0.id == id }) {
                key = setting.desired
            } else if let field = DeadCellsPackWorkbench.lockFields[id], DeadCellsMetricLocks.factors.contains(field) {
                key = field + "Locked"
            } else { throw DeadCellsPreferences.invalid }
            _ = try prefs.set(["feature": key, "value": value])
            return report(prefs, scope: .independent, confirming: id == "gameSpeed" ? id : nil)
        case "pack_action":
            let action = try admitted(params, prefs: prefs)
            let (command, arguments) = try nativeAction(action)
            _ = try send(controller, command, arguments, requestID: request.id, prefs: &prefs)
            return report(prefs, confirming: action.id)
        default: throw DeadCellsPreferences.invalid
        }
    }

    private struct Admitted {
        let id: String
        let owner: Fields
        let inputs: Fields
        let controls: [String: Fields]
    }

    /// No game action may acquire the current run, slot, scene or profile by
    /// default. The exact binding from the rendered control is mandatory.
    private func admitted(_ params: Fields, prefs: DeadCellsPreferences) throws -> Admitted {
        let page = workbench(prefs)
        let controls = page.report["controls"] as! [String: Fields]
        guard page.ready, let id = params["control"] as? String,
              let control = controls[id], control["issue"] == nil, let owner = control["binding"] as? Fields else {
            throw WorkerFailure("not_connected", "deadcells.live.actionUnavailable")
        }
        let expected = try owner.mapValues(BackendValue.init)
        let supplied = try params.filter { expected[$0.key] != nil }.mapValues(BackendValue.init)
        guard WorkbenchState.Control.sameBinding(expected, supplied) else {
            throw WorkerFailure("stale_run", "deadcells.live.staleRun")
        }
        var inputs = params.filter { owner[$0.key] == nil }
        inputs["control"] = nil
        return Admitted(id: id, owner: owner, inputs: inputs, controls: controls)
    }

    private func nativeAction(_ action: Admitted) throws -> (String, Fields) {
        let (id, owner, inputs, controls) = (action.id, action.owner, action.inputs, action.controls)
        func choice(_ controlID: String, value: Any?) throws {
            guard let id = value as? String,
                  (controls[controlID]?["choices"] as? [Fields])?.contains(where: {
                      $0["id"] as? String == id && $0["enabled"] as? Bool != false
                  }) == true else { throw WorkerFailure("invalid_value", "deadcells.live.actionUnavailable") }
        }
        func only(_ allowed: Set<String>, _ command: String, _ extra: Fields = [:], ownerKeys: [String] = []) throws -> (String, Fields) {
            guard Set(inputs.keys) == allowed else { throw DeadCellsPreferences.invalid }
            var params = extra
            for key in ownerKeys { params[key] = owner[key] }
            params.merge(inputs) { _, new in new }
            return (command, params)
        }
        if let field = DeadCellsPackWorkbench.lockFields[id] {
            return try only(["value"], "live_set", ["lockField": field],
                            ownerKeys: DeadCellsMetricLocks.runFields.contains(field) ? ["runId", "metricOwner"] : ["runId"])
        }
        if let setting = DeadCellsPackWorkbench.settings.first(where: { $0.id == id }) {
            return try only(["value"], "live_set", ["field": setting.field])
        }
        if let metric = DeadCellsPackWorkbench.metrics.first(where: { $0.id == id && $0.editable }) {
            return try only(["value"], "live_set", ["field": metric.field],
                            ownerKeys: DeadCellsLiveFields.metricOwnerFields.contains(metric.field) ? ["runId", "metricOwner"] : [])
        }
        // The local subject is sent explicitly with the common rendered
        // binding, never inferred from the Worker's latest inventory.
        func rendered(_ control: String) throws -> WorkbenchState.Control {
            guard let fields = controls[control] else { throw DeadCellsPreferences.invalid }
            return try JSONDecoder().decode(WorkbenchState.Control.self,
                                             from: JSONSerialization.data(withJSONObject: fields))
        }
        func equipment(_ allowed: Set<String>, _ command: String, choice input: String? = nil,
                       key: String? = nil) throws -> (String, Fields) {
            guard Set(inputs.keys) == allowed.union(["slot"]),
                  let slot = inputs["slot"] as? String,
                  let slots = owner["slots"] as? [String: Int],
                  let token = slots[slot] else { throw DeadCellsPreferences.invalid }
            guard try rendered(id).admitsSubject(slot) else {
                throw WorkerFailure("not_connected", "deadcells.live.actionUnavailable")
            }
            if let input, let key {
                guard let selected = inputs[key] as? String,
                      try rendered(input).admitsVariantChoice(selected, subject: slot) else {
                    throw DeadCellsPreferences.invalid
                }
            }
            var params = inputs
            params["runId"] = owner["runId"]
            params["token"] = token
            return (command, params)
        }
        let run = ["runId"], scene = ["runId", "sceneId"], item = ["runId", "slot", "token"]
        let profile = ["runId", "profileGeneration"]
        switch id {
        case "ammo", "ammoSecondary": return try only(["value"], "live_set", ["field": "ammo"], ownerKeys: item)
        case "liftCurse": return try only([], "live_set", ["field": "curseCounter", "value": 0], ownerKeys: ["runId", "metricOwner"])
        case "clearMalaise": return try only([], "live_set", ["field": "heroInfection", "value": 0],
                                            ownerKeys: ["runId", "metricOwner"])
        case "refillFlasks": return try only([], "live_refill_flasks", ownerKeys: run)
        case "addScroll": return try only([], "live_add_scroll", ownerKeys: run)
        case "revealMap": return try only([], "live_encounter", ["action": "reveal"], ownerKeys: scene)
        case "activateTeleporters": return try only([], "live_encounter", ["action": "teleporters"], ownerKeys: scene)
        case "teleportToExit": return try only(["id"], "live_encounter", ["action": "exit"], ownerKeys: scene)
        case "refreshShop": return try only([], "live_refresh_shop", ownerKeys: scene)
        case "restockShop": return try only([], "live_restock_shop", ownerKeys: scene)
        case "removeMutation": return try only(["id"], "live_mutation", ["action": "remove"], ownerKeys: run)
        case "acquireMutation":
            // The group only narrows the picker; do not send it to the game.
            let (_, params) = try only(["id", "group"], "live_mutation", ["action": "add"], ownerKeys: run)
            guard let identifier = inputs["id"] as? String, let group = inputs["group"] as? String,
                  let choice = (live?["mutationChoices"] as? [Fields])?.first(where: { $0["id"] as? String == identifier }) else {
                throw DeadCellsPreferences.invalid
            }
            let category = (choice["category"] as? String ?? "").lowercased()
            let actual = ["brutality", "tactics", "survival"].contains(category) ? category : "general"
            guard actual == group else { throw DeadCellsPreferences.invalid }
            return ("live_mutation", params.filter { $0.key != "group" })
        case "resetMutations": return try only([], "live_reset_mutations", ownerKeys: run)
        case "gearLevel": return try equipment(["level"], "live_gear_level")
        case "quality":
            var (_, params) = try equipment(["quality"], "live_gear_quality", choice: "gearQualityInput", key: "quality")
            guard let text = inputs["quality"] as? String, let quality = Int(text), String(quality) == text else { throw DeadCellsPreferences.invalid }
            params["quality"] = quality; return ("live_gear_quality", params)
        case "makeLegendary": return try equipment([], "live_make_legendary")
        case "reforge": return try equipment([], "live_reforge")
        case "setModifier":
            var (_, params) = try equipment(["id"], "live_affix", choice: "modifierChoice", key: "id")
            guard let choice = inputs["id"] as? String, let split = choice.firstIndex(of: ":"),
                  ["add", "remove"].contains(String(choice[..<split])), choice.index(after: split) != choice.endIndex else {
                throw DeadCellsPreferences.invalid
            }
            params["action"] = String(choice[..<split]); params["id"] = String(choice[choice.index(after: split)...])
            return ("live_affix", params)
        case "acquireEquipment":
            try choice("spawnChoice", value: inputs["id"])
            try choice("spawnQuality", value: inputs["quality"])
            var (_, params) = try only(["id", "level", "quality"], "live_spawn_equipment", ownerKeys: scene)
            guard let text = inputs["quality"] as? String, let quality = Int(text), String(quality) == text else { throw DeadCellsPreferences.invalid }
            params["quality"] = quality; return ("live_spawn_equipment", params)
        case "wearOutfit", "wearHead":
            return try only(["id"], id == "wearOutfit" ? "live_outfit" : "live_head", ownerKeys: ["runId", "generation"])
        case "unlockRune":
            try choice("unlockRuneChoice", value: inputs["runeId"])
            return try only(["runeId"], "live_grant_rune", ownerKeys: profile)
        case "unlockBlueprint", "unlockOutfit":
            guard let identifier = inputs["id"] as? String,
                  let choices = (live?["blueprintDiscovery"] as? Fields)?["choices"] as? [Fields],
                  choices.contains(where: { $0["id"] as? String == identifier && $0["category"] as? String == (id == "unlockBlueprint" ? "gear" : "outfit") }) else { throw DeadCellsPreferences.invalid }
            return try only(["id"], "live_blueprint_discovery", ["action": "discover"], ownerKeys: profile)
        case "collectorProgress": return try only([], "live_complete_collector", ownerKeys: profile + ["menuID", "id"])
        default: throw DeadCellsPreferences.invalid
        }
    }
}
