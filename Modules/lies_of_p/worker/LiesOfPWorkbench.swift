import Foundation

/// This pack projects only its declared controls. Keep BackendValue numbers,
/// bindings, omissions and text arguments intact without serializing and
/// decoding a full, generic WorkbenchState just to add receipt metadata.
private extension WorkbenchState.Text {
    var field: BackendValue {
        var fields: BackendFields = ["key": .string(key)]
        fields["arguments"] = arguments.map { .array($0.map(BackendValue.string)) }
        return .object(fields)
    }
}

private func control(value: BackendValue? = nil, active: Bool? = nil, dormant: Bool? = nil,
                     issue: WorkbenchState.Text? = nil, binding: BackendFields? = nil,
                     maximum: BackendValue? = nil, minimum: BackendValue? = nil, ceiling: BackendValue? = nil, detail: WorkbenchState.Text? = nil,
                     readback: WorkbenchState.Readback? = nil, subject: BackendFields? = nil,
                     inputEnabled: Bool? = nil, button: WorkbenchState.Text? = nil,
                     selected: BackendValue? = nil, latched: Bool? = nil) -> BackendValue {
    var fields: BackendFields = [:]
    fields["value"] = value
    fields["active"] = active.map(BackendValue.bool)
    fields["dormant"] = dormant.map(BackendValue.bool)
    fields["issue"] = issue?.field
    fields["binding"] = binding.map(BackendValue.object)
    fields["maximum"] = maximum
    fields["minimum"] = minimum
    fields["ceiling"] = ceiling
    fields["detail"] = detail?.field
    fields["subject"] = subject.map(BackendValue.object)
    fields["inputEnabled"] = inputEnabled.map(BackendValue.bool)
    fields["button"] = button?.field
    fields["selected"] = selected
    fields["latched"] = latched.map(BackendValue.bool)
    if let readback {
        var reading: BackendFields = ["kind": .string(readback.kind.rawValue)]
        reading["value"] = readback.value
        fields["readback"] = .object(reading)
    }
    return .object(fields)
}

struct LiesOfPWorkbenchPage {
    let fields: BackendFields
    var notice: WorkbenchState.ReceiptNotice? = nil

    func receipt(feedback: WorkbenchState.ShortcutFeedback?) -> BackendFields {
        var report = fields
        report["shortcutFeedback"] = feedback.map { .string($0.rawValue) }
        if let notice {
            report["notice"] = .object(["text": notice.text.field, "tone": .string(notice.tone.rawValue)])
        }
        return report
    }
}

extension LiesOfPObservation {
    var connected: Bool { state == .connected }
    var player: String? {
        guard connected, let binding, !binding.isEmpty else { return nil }
        return binding
    }
    var scope: BackendTargetScope { pid.map { .process(Int($0)) } ?? .observation }

    /// A verified eligible running target can connect regardless of how Steam started it.
    var connectionMode: WorkbenchState.ConnectionMode {
        switch state {
        case .connected, .available: .attachable
        case .notRunning: .launchOwned
        default: .offlineOnly
        }
    }

    var status: WorkbenchState.Text {
        switch state {
        case .connected: .init(awaitingObservation ? "liesOfP.status.awaitingObservation" :
                              player == nil ? "liesOfP.status.waiting" : "host.connected")
        case .restartRequired: .init("host.status.restartRequired")
        default: .init("liesOfP.status." + state.rawValue)
        }
    }

    var detail: WorkbenchState.Text {
        .init("liesOfP.status.detail." + (awaitingObservation ? "awaitingObservation" :
                                        connected && player == nil ? "waiting" : state.rawValue))
    }

    func workbench(settings: LiesOfPSettings, acquisitionDraft: LiesOfPAcquisitionDraft? = nil) -> LiesOfPWorkbenchPage {
        var controls: BackendFields = [:]
        let blocked = state == .restartRequired || state == .transportUnavailable ? detail : nil
        let unavailable = WorkbenchState.Text("liesOfP.error.eventUnavailable")
        func eventIssue(_ capability: LiesOfPEventCapabilities) -> WorkbenchState.Text? {
            !connected || policyCapabilities.contains(capability) ? nil : awaitingObservation ? detail : unavailable
        }
        let owner: BackendFields? = player.map { ["player": .string($0)] }
        // An editable number carries the limits the game has now, and its
        // owner only while an edit can actually be sent.
        func number(_ metric: LiesOfPMetric) -> BackendValue {
            guard player != nil, let current = metric.reading(in: self) else {
                return control(issue: player == nil ? detail : .init("liesOfP.workbench.issue.unavailable"))
            }
            let range = metric.range(in: self)
            // Stamina can go below zero after an attack. Preserve the native integer.
            return control(value: .integer(Int64(current)), issue: metric.issueKey(in: self).map { WorkbenchState.Text($0) },
                           binding: range == nil ? nil : owner,
                           maximum: metric.vital(in: self).map { .integer(Int64($0.maximum)) },
                           minimum: metric.isHumanity ? range.map { .integer(Int64($0.lowerBound)) } : nil,
                           ceiling: range.map { .integer(Int64($0.upperBound)) })
        }
        for metric in LiesOfPMetric.allCases { controls[metric.id] = number(metric) }
        // A non-gauge event toggle reports the currently admitted policy;
        // it says nothing about whether an actual sight, death, hit, dodge,
        // environmental buildup, consumable, reinforcement or grindstone event occurred. Invulnerability
        // shares the health reading only as an owner eligibility witness; it
        // is an independent pre-reaction toggle, never a second HP metric.
        for resource in LiesOfPResource.all {
            let chosen = settings[keyPath: resource.setting]
            let admitted = policyCapabilities.contains(resource.eventCapability)
            let eligible = resource.canBeActive(in: self)
            controls[resource.toggle] = control(value: .bool(chosen), active: resource.observedActive(in: self),
                                               dormant: admitted && chosen && !eligible, issue: eventIssue(resource.eventCapability))
        }
        // The selected item has its own capacity and name. The edit is usable
        // only for the capture whose nonce is bound to the action, never for a
        // new selection or character. The first row is safe to call in game.
        let playerIssue = blocked ?? (owner == nil ? (connected ? WorkbenchState.Text("liesOfP.error.notReady") : detail) : nil)
        func ownerIssue(_ capability: LiesOfPEventCapabilities) -> WorkbenchState.Text? {
            playerIssue ?? (eventCapabilities.contains(capability) ? nil : unavailable)
        }
        let itemIssue = ownerIssue(.selectedItem)
        if itemIssue == nil, let item = selectedItem, item.isValid, let player {
            let title = WorkbenchState.Text("liesOfP.feature.selectedItem.rule\(item.rule)",
                                            arguments: [String(item.count), String(item.cap), String(item.stored)])
            controls["querySelectedItem"] = control(binding: owner, subject: [
                "id": .string("item\(item.rule)"), "title": title.field
            ])
            let binding: BackendFields? = item.nonce.map { ["player": .string(player), "selectedNonce": .string($0)] }
            let pending = binding == nil ? WorkbenchState.Text("liesOfP.feature.selectedItem.savePending") : nil
            controls["setSelectedItemCount"] = control(issue: pending, binding: binding)
            controls["selectedItemCount"] = control(value: .integer(Int64(item.count)), issue: pending,
                                                     ceiling: .integer(Int64(item.cap)))
        } else {
            let refresh = itemIssue ?? WorkbenchState.Text("liesOfP.error.selectedItemRefresh")
            controls["querySelectedItem"] = control(issue: itemIssue, binding: itemIssue == nil ? owner : nil)
            controls["setSelectedItemCount"] = control(issue: refresh)
            controls["selectedItemCount"] = control(issue: refresh)
        }

        // Preview reads the current character and stages the number in the
        // Worker. Only the second row can submit that exact displayed plan.
        let humanityIssue = ownerIssue(.humanityIncrease)
        let sample = humanityCapture.flatMap { humanityIssue == nil && $0.isValid ? $0 : nil }
        let draft = acquisitionDraft.flatMap { $0.kind == .humanity && $0.isCurrent(in: self) ? $0 : nil }
        let previewIssue = humanityIssue ?? (sample?.remaining == 0 ? .init("liesOfP.error.acquisitionAtCap") : nil)
        var previewBinding = previewIssue == nil ? owner : nil
        if let draft { previewBinding?["editNonce"] = .string(draft.nonce) }
        // The initial +1 is a proposed amount, not a current value this action changes.
        // Editing reverses the installed preview; its frozen amount is sent unchanged.
        controls["queryHumanity"] = control(issue: previewIssue, binding: previewBinding,
            button: draft == nil ? nil : .init("liesOfP.feature.acquisition.editAmount"),
            latched: draft == nil ? nil : true)
        controls["humanityIncreaseAmount"] = control(
            value: draft.map { .integer(Int64($0.amount)) },
            issue: previewIssue, ceiling: sample.flatMap { $0.remaining > 0 ? .integer(Int64($0.remaining)) : nil },
            inputEnabled: draft == nil ? nil : false,
            selected: previewIssue == nil && draft == nil ? .integer(1) : nil)
        if let sample, let draft, let band = LiesOfPHumanityCapture.band(for: sample.points + draft.amount) {
            let title = WorkbenchState.Text("liesOfP.feature.acquisition.humanityPlan",
                arguments: [String(sample.points), String(sample.points + draft.amount), String(band)])
            controls["increaseHumanity"] = control(binding: [
                "player": .string(draft.player), "humanityNonce": .string(draft.nonce), "amount": .integer(Int64(draft.amount))
            ], subject: ["id": .string("humanity"), "title": title.field])
        } else {
            let pending = sample?.savePending == true
            let reason = pending ? WorkbenchState.Text("liesOfP.feature.acquisition.humanityPending")
                                 : previewIssue ?? .init("liesOfP.error.acquisitionStage")
            controls["increaseHumanity"] = control(issue: reason)
        }
        // Weight is an explicit stateful owner-bound action, not a pure menu
        // policy. A historical saved choice cannot arm a new character. A
        // pending cleanup has no confirmed affected state at all.
        let weightIssue: WorkbenchState.Text? = weightPending ? .init("liesOfP.error.weightCleanupPending")
            : blocked ?? (player == nil ? (connected ? .init("liesOfP.error.notReady") : detail)
                : eventCapabilities.contains(.weightPenalty) ? nil : unavailable)
        controls["removeWeightPenalty"] = control(value: .bool(weightArmed), active: weightActive,
            dormant: weightArmed && weightActive == false && !weightPending,
            issue: weightIssue, binding: weightIssue == nil ? owner : nil)
        // The next level's cost follows the level. It has no value of its own.
        let nextLevel = nextLevelErgo.map { WorkbenchState.Text("liesOfP.metric.level.next", arguments: [String($0)]) }
        for (id, reading) in [("ergo", ergo), ("level", level)] {
            if player != nil, let reading {
                controls[id] = control(value: .integer(Int64(reading)), binding: id == "ergo" ? owner : nil,
                                       detail: id == "level" ? nextLevel : nil)
            } else {
                controls[id] = control(issue: player == nil ? detail : .init("liesOfP.workbench.issue.unavailable"))
            }
        }
        // Historical targets can round-trip through old settings and profiles,
        // but the live attributes are read-only observations, never those targets.
        for (index, id) in LiesOfPSettings.attributeIDs.enumerated() {
            if player != nil, let observed = attributes, observed.count == LiesOfPSettings.attributeIDs.count {
                controls[id] = control(value: .integer(Int64(observed[index])))
            } else {
                controls[id] = control(issue: player == nil ? detail : .init("liesOfP.workbench.issue.unavailable"))
            }
        }
        let coefficient = connected ? speed.flatMap { $0.isFinite ? $0 : nil } : nil
        // Without an observed coefficient this is only a durable setting.
        // Retain the exact independently reported native value when present,
        // including a coefficient differing from the selected target.
        let speedReadback: WorkbenchState.Readback = coefficient.map { .init(kind: .configured, value: .init(number: $0)) }
            ?? .init(kind: .setting)
        // A speed gesture starts from the actual native coefficient. The
        // separate durable settings retain the explicit choice across scenes
        // without silently installing it on the new character.
        // The native Float32 is evidence, not the editor's decimal grid.
        // Canonicalize only an exact native encoding of a permitted 1% step.
        // Otherwise expose the observed coefficient without inventing a choice.
        let shownSpeed = coefficient.map { actual in
            let step = (actual * 100).rounded() / 100
            return LiesOfPSettings.validSpeed(step) && Double(Float(step)) == actual ? step : actual
        } ?? settings.speed
        controls["gameSpeed"] = control(value: .init(number: shownSpeed),
                                        issue: eventIssue(.gameSpeed), readback: speedReadback)
        // A confirmed native factor describes the currently admitted event
        // policy, not proof that a particular award or hit occurred. Menu
        // intent retains the setting without fabricating that live readback.
        for factor in LiesOfPMultiplier.all {
            let desired = settings[keyPath: factor.setting]
            let available = connected && eventCapabilities.contains(factor.capability)
            let actual = available ? self[keyPath: factor.reading] : nil
            let readback: WorkbenchState.Readback = actual.map {
                // Only the exact encoding of this requested native Float32
                // coefficient is canonicalized, never a nearby real value.
                .init(kind: .configured, value: .init(number: Double(Float(desired)) == $0 ? desired : $0))
            } ?? .init(kind: .setting)
            let issue = eventIssue(factor.capability)
            controls[factor.id] = control(value: .init(number: desired), issue: issue, readback: readback)
            let locked = settings.factorLocks.contains(factor.capability)
            let confirmed = player != nil && factorLocks.contains(factor.capability) && actual.map(Float.init) == Float(desired)
            controls[factor.id + "Lock"] = control(value: .bool(locked), active: confirmed,
                dormant: locked && !confirmed, issue: issue)
        }
        if let owner, ergo != nil, supportsErgoLock {
            controls["ergoLock"] = control(value: .bool(ergoTarget != nil),
                active: ergoTarget != nil && ergoTarget == ergo, binding: owner)
        } else {
            controls["ergoLock"] = control(issue: playerIssue ?? unavailable)
        }

        // A cleared override means the game decides. Keep zero distinct from
        // null so a player can disable critical hits and later restore them.
        let rate = connected && eventCapabilities.contains(.criticalRate) ? criticalRate : settings.criticalRate
        controls["criticalRate"] = control(value: rate.map { .integer(Int64($0)) } ?? .null,
                                            issue: eventIssue(.criticalRate))

        // Optional Trainer preparation is an explicit stopped-game action,
        // not a prerequisite for attaching an externally debug-signed game.
        // Restore requires the Worker's independently verified backup.
        let preparationIssue: WorkbenchState.Text = state == .notRunning
            ? .init("liesOfP.manage.signing." + preparation.rawValue) : detail
        controls["prepareSignature"] = control(issue: canPrepare && state == .notRunning ? nil : preparationIssue)
        controls["restoreSignature"] = control(issue: canRestore && state == .notRunning ? nil : preparationIssue)

        var issues: BackendFields = [:]
        if state != .notRunning { issues["launch"] = detail.field }
        if state != .available && !connected { issues["connect"] = detail.field }
        if !connected { issues["disconnect"] = detail.field }
        // Local desired-state clearing is available even when the native
        // route cannot confirm release; the Host selects localDisableAll.
        var report: BackendFields = [
            "connected": .bool(connected), "waiting": .bool(state == .available),
            "status": status.field, "detail": detail.field, "controls": .object(controls),
            "settings": .object(settings.fields), "connectionMode": .string(connectionMode.rawValue),
            "sessionIssues": .object(issues)
        ]
        // Core follows a newly available runtime. Once connected, Refresh
        // reads the current player without acquiring a second native lease.
        switch state {
        case _ where unsupportedBuild != nil:
            report["currentIssues"] = .array([.object(["id": .string(WorkbenchState.CurrentIssue.unsupportedGameID),
                "text": WorkbenchState.Text("liesOfP.status.detail.incompatible", arguments: [unsupportedBuild!]).field])])
        case .restartRequired:
            // Core recognizes this shared issue and suppresses it when its own
            // process fence already presents the same blocker. The detailed
            // game-specific recovery explanation remains in `detail`.
            report["currentIssues"] = .array([.object(["id": .string("connection"), "text": status.field])])
        case .signatureRequired, .incompatible, .transportUnavailable:
            report["currentIssues"] = .array([.object(["id": .string("connection"), "text": detail.field, "title": status.field])])
        default: break
        }
        if weightPending && connected {
            report["currentIssues"] = .array([.object(["id": .string("weightCleanup"),
                "text": WorkbenchState.Text("liesOfP.error.weightCleanupPending").field])])
        }
        if connected {
            report["gameVersion"] = gameVersion.map(BackendValue.string)
            report["runtimeRevision"] = runtimeRevision.map(BackendValue.string)
        }
        return .init(fields: report)
    }
}

/// Shortcut feedback is per request. It must never be repeated by status or
/// returned as part of the settings a replacement Worker receives.
struct LiesOfPReceipt: WorkerResponse {
    let state: LiesOfPWorkbenchPage
    let target: BackendTargetScope
    var feedback: WorkbenchState.ShortcutFeedback? = nil
    var profiles: BackendValue? = nil
    var shortcuts: BackendValue? = nil

    private var fields: BackendFields {
        var result: BackendFields = ["workbench": .object(state.receipt(feedback: feedback))]
        result["profiles"] = profiles
        result["shortcuts"] = shortcuts
        return result
    }

    func encode(id: String, identity: BackendProtocolExpectation) throws -> Data {
        try TypedWorkerReply(body: fields, target: target).encode(id: id, identity: identity)
    }

    var errorObservation: WorkerErrorObservation? {
        WorkerErrorObservation(fields: fields, target: target)
    }
}
