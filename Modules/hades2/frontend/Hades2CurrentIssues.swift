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
        append("operation", errorText)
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
            let hasReading = !Self.relativeStats.contains(id) || values.observedStatPercents[id] != nil
            if connected && hasReading && isStatLocked(id) && values.observedStatTargets[id] == target { continue }
            let title = TrainerTextToken(key: "hades2.stat.\(id)")
            if stat?.usesSeconds == true {
                append("stat.\(id)", title: title, value: number(target), key: "hades2.lock.pendingSeconds")
            } else if let percent = Hades2WorkbenchPercent.stats[id] {
                append("stat.\(id)", title: title, value: percent.display(target))
            } else {
                append("stat.\(id)", title: title, value: number(target) + (id == "manaRegen" ? "/s" : ""))
            }
        }
        let vitals: [String: (Bool, Double?, Double?)] = [
            "health": (values.healthLocked, values.health, values.maxHealth), "mana": (values.manaLocked, values.mana, values.maxMana),
            "armor": (values.armorLocked, values.armor, nil),
        ]
        for (id, target) in values.desiredLocks.vitals.sorted(by: { $0.key < $1.key }) {
            guard let current = target["current"] else { continue }
            let actual = vitals[id]
            if connected && actual?.0 == true && actual?.1 == current && actual?.2 == target["max"] { continue }
            let value = target["max"].map { number(current) + " / " + number($0) } ?? number(current)
            append("vital.\(id)", title: TrainerTextToken(key: "hades2.vital.\(id)"), value: value)
        }
        for (id, target) in values.desiredLocks.resources.sorted(by: { $0.key < $1.key }) {
            let actual = materials.resources.first { $0.id == id }
            let active = id == "Money" ? values.moneyLocked : actual?.locked == true
            let count = id == "Money" ? values.money : actual?.count
            if connected && active && count == target { continue }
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
        if let target = values.desiredLocks.rerolls, !connected || !values.rerollsLocked || values.rerolls != target {
            append("rerolls", title: TrainerTextToken(key: "hades2.metric.rerolls"), value: number(target))
        }
        if values.desiredLocks.biomeTime && (!connected || !values.biomeTimeLocked) {
            issues.append(TrainerCurrentIssue(id: "pendingLock.biomeTime",
                text: TrainerTextToken(key: "hades2.lock.pendingFreeze"),
                title: TrainerTextToken(key: "hades2.metric.biomeTime")))
        }
        return issues
    }
}
