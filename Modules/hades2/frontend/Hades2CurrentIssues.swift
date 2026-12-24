import Foundation
import TrainerCore

extension Hades2TrainerModel {
    var hostCurrentIssues: [TrainerCurrentIssue] {
        var issues: [TrainerCurrentIssue] = []
        func append(_ id: String, _ text: TrainerTextToken, title: TrainerTextToken? = nil) {
            guard !text.key.isEmpty else { return }
            issues.append(TrainerCurrentIssue(id: id, text: text, title: title))
        }
        if let result = notices.receivedActionResultText { append("result", result) }
        // Known action refusals are one-shot feedback; uncertain receipts
        // remain alongside their unresolved recovery state.
        let operation = errorText // Track the observed error even during a transient receipt.
        if notices.transientFailureReceiptID == nil { append("operation", operation) }
        if let local = localErrorToken, local != errorText { append("local", local) }
        if !settings.runtimeIssuePresentations.isEmpty {
            for issue in settings.runtimeIssuePresentations {
                let title: TrainerTextToken?
                switch issue.featureID {
                case "gameSpeed":
                    title = TrainerTextToken(key: "hades2.gameSpeed.title")
                case "damageMultiplier", "moneyMultiplier", "resourceMultiplier":
                    title = Hades2CheatCatalog.definition(id: issue.featureID)
                        .map { TrainerTextToken(key: $0.label.rawKey) }
                default:
                    title = ShortcutAction(rawValue: issue.featureID).map { TrainerTextToken(key: $0.presentationKey) }
                }
                append("runtime.\(issue.featureID)", issue.token, title: title)
            }
        } else {
            append("runtime", TrainerTextToken(key: runtimeIssue))
        }
        let warningLines = warning.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        if warningLines.count <= 1 {
            append("warning", TrainerTextToken(key: warning, arguments: warningArguments[warning] ?? []))
        } else {
            for (index, line) in warningLines.enumerated() {
                append(index == 0 ? "warning" : "warning.\(index)", TrainerTextToken(key: line, arguments: warningArguments[line] ?? []))
            }
        }
        if let recoveryText { append("recovery", recoveryText) }
        if runtimeImageRequired { append("runtime-image", runtimeImageRequirement) }
        issues += pendingLockIssues
        if status == "incompatible" {
            append("compatibility", TrainerTextToken(key: "hades2.status.unverifiedBanner"))
        } else if status == "restart_required", recoveryText == nil {
            append("recovery", statusTitle)
        }
        return issues
    }

    // Current Issues and Values must agree on whether the requested target is live.
    func statLockAwaitingEffect(_ id: String) -> Bool {
        guard let target = values.desiredLocks.stats[id] else { return false }
        let hasReading = !Self.relativeStats.contains(id) || values.observedStatPercents[id] != nil
        return !connected || !hasReading || !isStatLocked(id) || values.observedStatTargets[id] != target
    }

    func vitalLockAwaitingEffect(_ id: String) -> Bool {
        guard let target = values.desiredLocks.vitals[id], let current = target["current"] else { return false }
        let actual: (Bool, Double?, Double?)
        switch id {
        case "health": actual = (values.healthLocked, values.health, values.maxHealth)
        case "mana": actual = (values.manaLocked, values.mana, values.maxMana)
        case "armor": actual = (values.armorLocked, values.armor, nil)
        default: return true
        }
        return !connected || !actual.0 || actual.1 != current || actual.2 != target["max"]
    }

    var moneyLockAwaitingEffect: Bool {
        guard let target = values.desiredLocks.resources["Money"] else { return false }
        return !connected || !values.moneyLocked || values.money != target
    }

    var rerollLockAwaitingEffect: Bool {
        guard let target = values.desiredLocks.rerolls else { return false }
        return !connected || !values.rerollsLocked || values.rerolls != target
    }

    var biomeLockAwaitingEffect: Bool {
        values.desiredLocks.biomeTime && (!connected || !values.biomeTimeLocked)
    }

    private var pendingLockIssues: [TrainerCurrentIssue] {
        var issues: [TrainerCurrentIssue] = []
        func number(_ value: Double) -> String { String(format: "%g", value) }
        func append(_ id: String, title: TrainerTextToken, value: String, key: String = "hades2.lock.pendingValue") {
            issues.append(TrainerCurrentIssue(
                id: "pendingLock.\(id)",
                text: TrainerTextToken(key: key, arguments: [value]),
                title: title
            ))
        }
        for (id, target) in values.desiredLocks.stats.sorted(by: { $0.key < $1.key }) {
            let stat = Hades2BoonStat(rawValue: id)
            guard statLockAwaitingEffect(id) else { continue }
            let title = TrainerTextToken(key: "hades2.stat.\(id)")
            if stat?.usesSeconds == true {
                append("stat.\(id)", title: title, value: number(target), key: "hades2.lock.pendingSeconds")
            } else if let percent = Hades2WorkbenchPercent.stats[id] {
                append("stat.\(id)", title: title, value: percent.display(target))
            } else {
                append("stat.\(id)", title: title, value: number(target),
                       key: id == "manaRegen" ? "hades2.lock.pendingPerSecond" : "hades2.lock.pendingValue")
            }
        }
        for (id, target) in values.desiredLocks.vitals.sorted(by: { $0.key < $1.key }) {
            guard let current = target["current"] else { continue }
            guard vitalLockAwaitingEffect(id) else { continue }
            let value = target["max"].map { number(current) + " / " + number($0) } ?? number(current)
            append("vital.\(id)", title: TrainerTextToken(key: "hades2.vital.\(id)"), value: value)
        }
        for (id, target) in values.desiredLocks.resources.sorted(by: { $0.key < $1.key }) {
            let actual = materials.resources.first { $0.id == id }
            if id == "Money" {
                guard moneyLockAwaitingEffect else { continue }
            } else if connected && actual?.locked == true && actual?.count == target { continue }
            let title: TrainerTextToken
            if id == "Money" {
                title = TrainerTextToken(key: "hades2.vital.runGold")
            } else if let definition = materials.display.definitions(connected: connected, observed: materials.resources)
                .first(where: { $0.id == id }) ?? actual?.definition {
                title = TrainerTextToken(key: "hades2.lock.resource", arguments: [definition.name, definition.englishName])
            } else {
                title = TrainerTextToken(key: "hades2.lock.resource", arguments: [id])
            }
            append("resource.\(id)", title: title, value: number(target))
        }
        for (id, target) in values.desiredLocks.elements.sorted(by: { $0.key < $1.key }) {
            let actual = values.elements.first { $0.id == id }
            if connected && actual?.locked == true && actual?.count == target { continue }
            append("element.\(id)", title: TrainerTextToken(key: "hades2.element.\(id)"), value: number(target))
        }
        if let target = values.desiredLocks.rerolls, rerollLockAwaitingEffect {
            append("rerolls", title: TrainerTextToken(key: "hades2.metric.rerolls"), value: number(target))
        }
        if biomeLockAwaitingEffect {
            issues.append(TrainerCurrentIssue(id: "pendingLock.biomeTime",
                text: TrainerTextToken(key: "hades2.lock.pendingFreeze"),
                title: TrainerTextToken(key: "hades2.metric.biomeTime")))
        }
        return issues
    }
}
