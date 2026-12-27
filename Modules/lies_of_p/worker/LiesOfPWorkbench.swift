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
                     maximum: BackendValue? = nil, ceiling: BackendValue? = nil, detail: WorkbenchState.Text? = nil,
                     readback: WorkbenchState.Readback? = nil, subject: BackendFields? = nil) -> BackendValue {
    var fields: BackendFields = [:]
    fields["value"] = value
    fields["active"] = active.map(BackendValue.bool)
    fields["dormant"] = dormant.map(BackendValue.bool)
    fields["issue"] = issue?.field
    fields["binding"] = binding.map(BackendValue.object)
    fields["maximum"] = maximum
    fields["ceiling"] = ceiling
    fields["detail"] = detail?.field
    fields["subject"] = subject.map(BackendValue.object)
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
        case .connected: .init(player == nil ? "liesOfP.status.waiting" : "host.connected")
        case .restartRequired: .init("host.status.restartRequired")
        default: .init("liesOfP.status." + state.rawValue)
        }
    }

    var detail: WorkbenchState.Text {
        .init("liesOfP.status.detail." + (connected && player == nil ? "waiting" : state.rawValue))
    }

    var refillIssue: WorkbenchState.Text? {
        guard player != nil else { return connected ? .init("liesOfP.error.notReady") : detail }
        // The one-shot promises every gauge, not the subset currently readable.
        // Independent per-gauge choices still work when another gauge is missing.
        guard LiesOfPResource.gauges.allSatisfy({ $0.currentReading(in: self) != nil }) else {
            return .init("liesOfP.workbench.issue.unavailable")
        }
        return nil
    }

    func workbench(settings: LiesOfPSettings, acquisitionDraft: LiesOfPAcquisitionDraft? = nil) -> LiesOfPWorkbenchPage {
        var controls: BackendFields = [:]
        let blocked = state == .restartRequired ? detail : nil
        let unavailable = WorkbenchState.Text("liesOfP.error.eventUnavailable")
        func eventIssue(_ capability: LiesOfPEventCapabilities) -> WorkbenchState.Text? {
            blocked ?? (policyCapabilities.contains(capability) ? nil : unavailable)
        }
        // A non-gauge event toggle reports the currently admitted policy;
        // it says nothing about whether an actual sight, death, hit, dodge,
        // environmental buildup, consumable, reinforcement or grindstone event occurred. Invulnerability
        // shares the health reading only as an owner eligibility witness; it
        // is an independent pre-reaction toggle, never a second HP metric.
        for resource in LiesOfPResource.all {
            let reading = player == nil ? nil : resource.currentReading(in: self)
            let chosen = settings[keyPath: resource.setting]
            let admitted = policyCapabilities.contains(resource.eventCapability)
            let observed = eventCapabilities.contains(resource.eventCapability)
            let eligible = resource.canBeActive(in: self)
            controls[resource.toggle] = control(value: .bool(chosen), active: observed && eligible && activeMask & resource.bit != 0,
                                               dormant: admitted && chosen && !eligible, issue: eventIssue(resource.eventCapability))
            guard resource.hasMetric else { continue }
            if let reading {
                // Stamina can go below zero after an attack. Preserve the native integer.
                controls[resource.id] = control(value: .integer(Int64(reading.current)), maximum: .integer(Int64(reading.maximum)))
            } else {
                controls[resource.id] = control(issue: player == nil ? detail : .init("liesOfP.workbench.issue.unavailable"))
            }
        }
        let owner: BackendFields? = player.map { ["player": .string($0)] }
        let selectedReady = owner != nil && connected && eventCapabilities.contains(.selectedItem)
        let selectedUnavailable = blocked ?? WorkbenchState.Text("liesOfP.error.eventUnavailable")
        controls["querySelectedItem"] = control(issue: selectedReady ? nil : selectedUnavailable,
                                                  binding: selectedReady ? owner : nil)
        if selectedReady, let item = selectedItem, item.isValid, let player {
            let itemDetail = WorkbenchState.Text("liesOfP.feature.selectedItem.rule\(item.rule)",
                                                  arguments: [String(item.cap), String(item.stored)])
            let itemBinding: BackendFields? = item.nonce.map { ["player": .string(player), "selectedNonce": .string($0)] }
            controls["selectedItemCount"] = control(value: .integer(Int64(item.count)),
                issue: itemBinding == nil ? .init("liesOfP.feature.selectedItem.savePending") : nil,
                binding: itemBinding, ceiling: .integer(Int64(item.cap)), detail: itemDetail)
        } else {
            controls["selectedItemCount"] = control(issue: selectedReady ? .init("liesOfP.error.selectedItemRefresh") : selectedUnavailable)
        }
        // Explicit capture, stage, confirm. The numeric field is a Worker-only
        // draft, while the confirmed-action binding carries the exact amount
        // and captured nonce. No live packet is sent by editing this number.
        let humanReady = owner != nil && connected && eventCapabilities.contains(.humanityIncrease)
        let wheelReady = owner != nil && connected && eventCapabilities.contains(.wheelGrant)
        let captureRequired=WorkbenchState.Text("liesOfP.error.acquisitionRefresh")
        let stageRequired=WorkbenchState.Text("liesOfP.error.acquisitionStage")
        let atCap=WorkbenchState.Text("liesOfP.error.acquisitionAtCap")
        controls["queryHumanity"]=control(issue:humanReady ? nil : selectedUnavailable,binding:humanReady ? owner : nil)
        controls["queryWheel"]=control(issue:wheelReady ? nil : selectedUnavailable,binding:wheelReady ? owner : nil)
        let draft = acquisitionDraft.flatMap { $0.isCurrent(in:self) ? $0 : nil }
        if humanReady, let sample=humanityCapture, sample.isValid, let player {
            let key=sample.savePending ? "liesOfP.feature.acquisition.humanityCapturedPending" : "liesOfP.feature.acquisition.humanityCaptured"
            controls["capturedHumanity"]=control(value:.integer(Int64(sample.points)),detail:.init(key,arguments:[String(sample.band)]))
            if let nonce=sample.nonce, sample.remaining>0 {
                let humanDraft=draft.flatMap { $0.kind == .humanity ? $0 : nil }
                let inputBinding:BackendFields=["player":.string(player),"humanityNonce":.string(nonce)]
                controls["humanityIncreaseAmount"]=control(value:.integer(Int64(humanDraft?.amount ?? 0)),
                    binding:inputBinding,ceiling:.integer(Int64(sample.remaining)),detail:.init("liesOfP.feature.acquisition.amountDetail",arguments:[String(sample.remaining)]))
                if let humanDraft, let band=LiesOfPHumanityCapture.band(for:sample.points+humanDraft.amount) {
                    let binding=inputBinding.merging(["amount":.integer(Int64(humanDraft.amount))]) { _,new in new }
                    controls["increaseHumanity"]=control(binding:binding,subject:[
                        "id":.string("humanity"),"title":WorkbenchState.Text("liesOfP.feature.acquisition.humanityPlan",
                            arguments:[String(humanDraft.amount),String(sample.points+humanDraft.amount),String(band)]).field])
                } else { controls["increaseHumanity"]=control(issue:stageRequired) }
            } else {
                let issue=sample.savePending ? WorkbenchState.Text("liesOfP.feature.acquisition.humanityPending") : atCap
                controls["humanityIncreaseAmount"]=control(issue:issue)
                controls["increaseHumanity"]=control(issue:issue)
            }
        } else {
            let issue=humanReady ? captureRequired : selectedUnavailable
            controls["capturedHumanity"]=control(issue:issue)
            controls["humanityIncreaseAmount"]=control(issue:issue)
            controls["increaseHumanity"]=control(issue:issue)
        }
        if wheelReady, let sample=wheelCapture, sample.isValid, let player {
            let key=sample.savePending ? "liesOfP.feature.acquisition.wheelCapturedPending" : "liesOfP.feature.acquisition.wheelCaptured"
            controls["capturedWheel"]=control(value:.integer(Int64(sample.count)),detail:.init(key,arguments:[String(sample.cap),String(sample.stored)]))
            if let nonce=sample.nonce, sample.remaining>0 {
                let wheelDraft=draft.flatMap { $0.kind == .wheel ? $0 : nil }
                let inputBinding:BackendFields=["player":.string(player),"wheelNonce":.string(nonce)]
                controls["wheelGrantAmount"]=control(value:.integer(Int64(wheelDraft?.amount ?? 0)),
                    binding:inputBinding,ceiling:.integer(Int64(sample.remaining)),detail:.init("liesOfP.feature.acquisition.amountDetail",arguments:[String(sample.remaining)]))
                if let wheelDraft {
                    let binding=inputBinding.merging(["amount":.integer(Int64(wheelDraft.amount))]) { _,new in new }
                    controls["grantWheel"]=control(binding:binding,subject:[
                        "id":.string("wheel"),"title":WorkbenchState.Text("liesOfP.feature.acquisition.wheelPlan",
                            arguments:[String(wheelDraft.amount),String(sample.count+wheelDraft.amount)]).field])
                } else { controls["grantWheel"]=control(issue:stageRequired) }
            } else {
                let issue=sample.savePending ? WorkbenchState.Text("liesOfP.feature.acquisition.wheelPending") : atCap
                controls["wheelGrantAmount"]=control(issue:issue)
                controls["grantWheel"]=control(issue:issue)
            }
        } else {
            let issue=wheelReady ? captureRequired : selectedUnavailable
            controls["capturedWheel"]=control(issue:issue)
            controls["wheelGrantAmount"]=control(issue:issue)
            controls["grantWheel"]=control(issue:issue)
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
        let oneShotIssue = refillIssue
        controls["refill"] = control(issue: oneShotIssue, binding: oneShotIssue == nil ? owner : nil)
        for (id, reading) in [("ergo", ergo), ("level", level), ("nextLevelErgo", nextLevelErgo),
                              ("humanity", humanity), ("humanityLevel", humanityLevel)] {
            if player != nil, let reading {
                controls[id] = control(value: .integer(Int64(reading)), binding: id == "ergo" ? owner : nil)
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
        let coefficient = connected ? speed.flatMap { $0.isFinite ? BackendValue(number: $0) : nil } : nil
        // Without an observed coefficient this is only a durable setting.
        // Retain the exact independently reported native value when present,
        // including a coefficient differing from the selected target.
        let speedReadback: WorkbenchState.Readback = coefficient.map { .init(kind: .configured, value: $0) }
            ?? .init(kind: .setting)
        controls["gameSpeed"] = control(value: .init(number: settings.speed), issue: eventIssue(.gameSpeed), readback: speedReadback)
        // A confirmed native factor describes the currently admitted event
        // policy, not proof that a particular award or hit occurred. Menu
        // intent retains the setting without fabricating that live readback.
        let factors: [(String, LiesOfPEventCapabilities, Double, Double?)] = [
            ("ergoGainMultiplier", .ergoGain, settings.ergoGain, ergoGainFactor),
            ("damageMultiplier", .damage, settings.damageFactor, damageFactor),
            ("defenseMultiplier", .defense, settings.defenseFactor, defenseFactor),
            ("movementSpeedMultiplier", .movement, settings.movementFactor, movementFactor),
            ("attackSpeedMultiplier", .attackSpeed, settings.attackSpeedFactor, attackSpeedFactor),
            ("perfectGuardMultiplier", .perfectGuard, settings.guardFactor, guardFactor),
            ("enemyAnimationMultiplier", .enemyAnimation, settings.enemyAnimationFactor, enemyAnimationFactor)
        ]
        for (id, capability, desired, observed) in factors {
            let reported = connected && eventCapabilities.contains(capability)
                ? observed.flatMap { $0.isFinite ? BackendValue(number: $0) : nil } : nil
            let readback: WorkbenchState.Readback = reported.map { .init(kind: .configured, value: $0) } ?? .init(kind: .setting)
            controls[id] = control(value: .init(number: desired), issue: eventIssue(capability), readback: readback)
        }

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
        issues["disableAll"] = blocked?.field
        var report: BackendFields = [
            "connected": .bool(connected), "waiting": .bool(state == .available),
            "status": status.field, "detail": detail.field, "controls": .object(controls),
            "settings": .object(settings.fields), "connectionMode": .string(connectionMode.rawValue),
            "sessionIssues": .object(issues)
        ]
        // Core follows a newly available runtime. Once connected, Refresh
        // reads the current player without acquiring a second native lease.
        switch state {
        case .restartRequired:
            // Core recognizes this shared issue and suppresses it when its own
            // process fence already presents the same blocker. The detailed
            // game-specific recovery explanation remains in `detail`.
            report["currentIssues"] = .array([.object(["id": .string("connection"), "text": status.field])])
        case .signatureRequired, .incompatible:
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
