import SwiftUI
import TrainerCore

enum DeadCellsWorkbenchSection: String, CaseIterable, Identifiable {
    case values, common, mutations, equipment, encounters, management

    var id: String { "deadcells-workbench-\(rawValue)" }
    var titleKey: String { "deadcells.section.\(rawValue)" }

    var icon: String {
        switch self {
        case .values: TrainerSemanticIcon.Section.metrics
        case .common: TrainerSemanticIcon.Section.general
        case .mutations: TrainerSemanticIcon.Section.effects
        case .equipment: TrainerSemanticIcon.Section.inventory
        case .encounters: TrainerSemanticIcon.Section.navigation
        case .management: TrainerSemanticIcon.Section.settings
        }
    }
}

enum DeadCellsRunField: String, CaseIterable, Identifiable {
    case life, maxLife, money, cells, gameTimeS
    case healings, brutalityTier, tacticTier, survivalTier, debt, curseCounter, heroInfection
    case lifeLock, stopGameTime, gameSpeed

    var id: String { rawValue }
    var titleKey: String { self == .gameTimeS ? "deadcells.live.runTimer" : "deadcells.field.\(rawValue)" }

    var section: DeadCellsWorkbenchSection {
        switch self {
        case .lifeLock, .stopGameTime, .gameSpeed: .common
        default: .values
        }
    }

    var icon: String {
        switch self {
        case .life, .maxLife: TrainerSemanticIcon.Concept.vitality
        case .lifeLock: TrainerSemanticIcon.Concept.protection
        case .money, .debt: TrainerSemanticIcon.Concept.currency
        case .cells: TrainerSemanticIcon.Concept.item
        case .gameTimeS, .stopGameTime: TrainerSemanticIcon.Concept.timer
        case .gameSpeed: TrainerSemanticIcon.Concept.timeScale
        case .healings: TrainerSemanticIcon.Concept.energy
        case .brutalityTier: TrainerSemanticIcon.Concept.impact
        case .tacticTier: TrainerSemanticIcon.Concept.precision
        case .survivalTier: TrainerSemanticIcon.Concept.defense
        case .curseCounter: "exclamationmark.triangle"
        case .heroInfection: "aqi.medium"
        }
    }

    var tint: Color {
        switch self {
        case .life, .brutalityTier: .pink
        case .money, .debt: .yellow
        case .cells, .healings: .cyan
        case .tacticTier: .purple
        case .survivalTier: .green
        default: .secondary
        }
    }

    static let details: [Self] = [.healings, .brutalityTier, .tacticTier, .survivalTier, .debt, .curseCounter, .heroInfection]

    var cheat: TrainerCheatDefinition {
        TrainerCheatDefinition(
            id: rawValue,
            kind: self == .gameSpeed ? .value : .toggle,
            label: .key(titleKey), icon: icon,
            action: .init(command: DeadCellsCommand.liveSet.rawValue, valueParam: "value"),
            shortcutID: DeadCellsShortcut(rawValue: rawValue)?.rawValue
        )
    }
}

enum DeadCellsShortcut: String, CaseIterable {
    case lifeLock, stopGameTime, disableAll

    var titleKey: String {
        switch self {
        case .lifeLock: DeadCellsRunField.lifeLock.titleKey
        case .stopGameTime: DeadCellsRunField.stopGameTime.titleKey
        case .disableAll: "host.disableAll"
        }
    }

    var icon: String {
        switch self {
        case .lifeLock: DeadCellsRunField.lifeLock.icon
        case .stopGameTime: DeadCellsRunField.stopGameTime.icon
        case .disableAll: TrainerSemanticIcon.Tool.disableAll
        }
    }
}

enum DeadCellsWorkbenchCatalog {
    struct Entry: Identifiable {
        let section: DeadCellsWorkbenchSection
        let titleKey: String
        let icon: String
        var id: String { titleKey }
        var searchAnchor: String? {
            if let field = DeadCellsRunField.allCases.first(where: { $0.titleKey == titleKey }) {
                return "deadcells-control-\(field == .maxLife ? DeadCellsRunField.life.rawValue : field.rawValue)"
            }
            switch titleKey {
            case "deadcells.live.spawnEquipment": return "deadcells-control-equipmentDrop"
            case "deadcells.affix.title": return "deadcells-control-affixes"
            case "deadcells.mutation.add": return "deadcells-control-addMutation"
            case "deadcells.mutation.remove": return "deadcells-control-removeMutation"
            case "deadcells.save.title": return "trainer-management-saveEditor"
            case "deadcells.mod.title": return "trainer-management-deadcells-workshop"
            case "host.saveManagement": return "trainer-management-saveManagement"
            case "host.shortcutSettings": return "trainer-management-shortcuts"
            case "deadcells.diagnostics.title": return "trainer-management-diagnostics"
            case "host.disableAll": return "trainer-management-disableAll"
            default: break
            }
            let prefix = "deadcells.encounter."
            let key = String(titleKey.dropFirst(prefix.count))
            guard titleKey.hasPrefix(prefix), ["reveal", "spawn", "clear", "travel"].contains(key) else { return nil }
            return "deadcells-control-\(key)"
        }
    }

    static let entries =
        DeadCellsWorkbenchSection.allCases.map { Entry(section: $0, titleKey: $0.titleKey, icon: $0.icon) }
        + DeadCellsRunField.allCases.map { Entry(section: $0.section, titleKey: $0.titleKey, icon: $0.icon) }
        + [
            Entry(section: .equipment, titleKey: "deadcells.live.spawnEquipment", icon: TrainerSemanticIcon.Action.generate),
            Entry(section: .equipment, titleKey: "deadcells.affix.title", icon: TrainerSemanticIcon.Action.edit),
            Entry(section: .mutations, titleKey: "deadcells.mutation.add", icon: TrainerSemanticIcon.Action.acquire),
            Entry(section: .mutations, titleKey: "deadcells.mutation.remove", icon: TrainerSemanticIcon.Action.remove),
            Entry(section: .encounters, titleKey: "deadcells.encounter.reveal", icon: TrainerSemanticIcon.Section.navigation),
            Entry(section: .encounters, titleKey: "deadcells.encounter.spawn", icon: TrainerSemanticIcon.Concept.impact),
            Entry(section: .encounters, titleKey: "deadcells.encounter.clear", icon: TrainerSemanticIcon.Action.remove),
            Entry(section: .encounters, titleKey: "deadcells.encounter.travel", icon: TrainerSemanticIcon.Section.navigation),
            Entry(section: .management, titleKey: "deadcells.save.title", icon: TrainerSemanticIcon.Tool.saveEditor),
            Entry(section: .management, titleKey: "deadcells.mod.title", icon: TrainerSemanticIcon.Concept.controls),
            Entry(section: .management, titleKey: "host.saveManagement", icon: TrainerSemanticIcon.Tool.saveManagement),
            Entry(section: .management, titleKey: "host.shortcutSettings", icon: TrainerSemanticIcon.Tool.shortcuts),
            Entry(section: .management, titleKey: "deadcells.diagnostics.title", icon: TrainerSemanticIcon.Tool.diagnostics),
            Entry(section: .management, titleKey: "host.disableAll", icon: TrainerSemanticIcon.Tool.disableAll),
        ]

    static func matches(_ query: String, resolving resolve: (String) -> [String]) -> [Entry] {
        TrainerWorkbenchSearch.matches(query, entries: entries) { entry in
            resolve(entry.titleKey) + (entry.section.titleKey == entry.titleKey ? [] : resolve(entry.section.titleKey))
        }
    }
}
