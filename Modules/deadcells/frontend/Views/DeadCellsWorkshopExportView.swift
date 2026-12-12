import AppKit
import SwiftUI
import TrainerCore

struct DeadCellsWorkshopExportView: View {
    let backendReady: Bool
    let isBusy: Bool
    let catalog: DeadCellsWorkshopCatalog?
    let receipt: URL?
    let failure: TrainerTextToken?
    let onRead: (URL) -> Void
    let onExport: (URL, URL, [String: DeadCellsWorkshopValue]) -> Void

    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @Environment(\.trainerCloseToolWindow) private var closeWindow
    @State private var draft = DeadCellsWorkshopDraft()

    var body: some View {
        TrainerSheetScaffold(title: text("deadcells.workshop.title"),
                             icon: .workshop, width: 680, minimumWidth: 480) {
            if isBusy { TrainerLoadingIndicator() }
        } content: {
            VStack(alignment: .leading, spacing: theme.sectionSpacing) {
                Text(text("deadcells.workshop.explanation"))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                TrainerSaveEditorFailureBanner(failures: failure.map { [$0] } ?? [])
                sourceRow.trainerGroupedRows()
                if let catalog, !catalog.rules.isEmpty {
                    ruleList(catalog)
                } else {
                    TrainerEmptyState(text: text(catalog == nil ? "deadcells.workshop.noSource"
                                                : "deadcells.workshop.empty"))
                        .frame(maxWidth: .infinity)
                }
                if let receipt { receiptPanel(receipt) }
            }
        } footer: {
            HStack {
                TrainerSecondaryActionButton(title: text("deadcells.workshop.reset"),
                                             enabled: !draft.isEmpty && !isBusy, widthRole: .sheet) {
                    draft = DeadCellsWorkshopDraft()
                }
                Spacer()
                TrainerSecondaryActionButton(title: text("host.done"), enabled: !isBusy, widthRole: .sheet) {
                    closeWindow?()
                }
                TrainerPrimaryActionButton(title: text("deadcells.workshop.export"),
                                           enabled: canExport, widthRole: .sheet, action: chooseDestination)
                    .accessibilityIdentifier("deadcells.workshop.export")
            }
        }
        .trainerDismissTextEditingOnClickAway()
        .onChange(of: catalog) { draft = DeadCellsWorkshopDraft() }
    }

    private var sourceRow: some View {
        TrainerLabeledControlRow(title: text("deadcells.workshop.source"), icon: TrainerSemanticIcon.Tool.saveFolder,
                                 tint: theme.inactive, emphasized: false) {
            if let catalog {
                Text(catalog.sourcePath)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(catalog.sourcePath)
            }
            TrainerSecondaryActionButton(title: text("deadcells.workshop.chooseSource"),
                                         enabled: backendReady && !isBusy, widthRole: .sheet, action: chooseArchive)
        }
    }

    private static func categoryIcon(_ category: String) -> TrainerSemanticIcon {
        switch category {
        case "combat": .burst
        case "movement": .shoe
        case "resources": .box
        case "equipment": .armor
        case "world": .map
        default: .controls
        }
    }

    private static func ruleIcon(_ rule: DeadCellsWorkshopRule) -> TrainerSemanticIcon {
        switch rule.id {
        case "health": DeadCellsWorkbench.health.icon
        case "weaponDamage": DeadCellsCheats.damageMultiplier.icon
        case "criticalDamage": .sharpStar
        case "weaponAnimation": .slashes
        case "attackRecovery": .refresh
        case "skillCooldown": .timer
        case "enemyLife": .enemyHeart
        case "enemyAttack": .enemyBurst
        case "enemyAttackCooldown": .hourglass
        case "enemySpeed": .dash
        case "rally": .medicalShield
        case "hitProtection": .shield
        case "flaskHealing": DeadCellsWorkbench.flasks.icon
        case "runSpeed": .wingedShoe
        case "rollCooldown": .dash
        case "jumpStrength": .jump
        case "gravity": .dropCrystal
        case "gold": DeadCellsWorkbench.gold.icon
        case "cells": DeadCellsWorkbench.cells.icon
        case "shopPrices": .coinStacks
        case "blueprintPrices": DeadCellsWorkbench.unlockBlueprint.icon
        case "blueprintDrops": DeadCellsCheats.blueprintDropChance.icon
        case "startingLootLevel": DeadCellsWorkbench.gearLevel.icon
        case "ammo": DeadCellsWorkbench.ammo.icon
        case "ammoRecovery": .refresh
        case "normalScrolls": .scroll
        case "dualScrolls": .addScroll
        case "mobDensity": .people
        case "eliteRoomChance": .crown
        case "timedDoors": .timer
        case "trapFrequency": .claws
        case "runeGates": .tablet
        case "bossGates": .diamondCell
        case "openFountains": .pool
        case "openDifficultyExits": .exit
        case "removeCarriedMalaise": DeadCellsCheats.clearMalaise.icon
        default: categoryIcon(rule.category)
        }
    }

    private func ruleList(_ catalog: DeadCellsWorkshopCatalog) -> some View {
        let categoryOrder = ["combat", "movement", "resources", "equipment", "world"]
        let groups = Dictionary(grouping: catalog.rules, by: \.category)
        let categories = categoryOrder.filter { groups[$0] != nil }
            + groups.keys.filter { !categoryOrder.contains($0) }.sorted()
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: theme.pageSpacing) {
                ForEach(categories, id: \.self) { category in
                    if let rules = groups[category] {
                        TrainerSection(
                            title: text("deadcells.category.\(category)"), icon: Self.categoryIcon(category)
                        ) {
                            VStack(spacing: 0) {
                                ForEach(rules) { rule in
                                    if rule.id != rules.first?.id { Divider() }
                                    ruleRow(rule)
                                }
                            }
                            .trainerGroupedRows()
                        }
                    }
                }
            }
        }
        .frame(minHeight: 240, idealHeight: 425, maxHeight: .infinity)
    }

    private func ruleRow(_ rule: DeadCellsWorkshopRule) -> some View {
        let title = text(rule.titleKey)
        return TrainerLabeledControlRow(title: title, icon: Self.ruleIcon(rule),
                                       tint: theme.inactive, emphasized: false) {
            switch rule.control {
            case .toggle(let value):
                TrainerToggleControl(title: title, isOn: draft.toggles[rule.id] ?? value,
                                     enabled: !isBusy, onChange: { next in
                    draft.toggles[rule.id] = next == value ? nil : next
                })
                .accessibilityIdentifier("deadcells.workshop.\(rule.id)")
            case .integer(let value, let minimum, let maximum):
                numberField(rule, title: title, defaultText: String(value), rangeKey: "deadcells.workshop.integerRange",
                            min: String(minimum), max: String(maximum))
            case .number(let value, let minimum, let maximum):
                numberField(rule, title: title, defaultText: DeadCellsWorkshopRule.display(value),
                            rangeKey: "deadcells.workshop.range", min: DeadCellsWorkshopRule.display(minimum),
                            max: DeadCellsWorkshopRule.display(maximum))
            }
        }
    }

    private func numberField(_ rule: DeadCellsWorkshopRule, title: String, defaultText: String,
                             rangeKey: String, min: String, max: String) -> some View {
        let binding = Binding<String>(get: { draft.numbers[rule.id] ?? defaultText }, set: { value in
            draft.numbers[rule.id] = value == defaultText ? nil : value
        })
        return TrainerNumberField(text: binding, accessibilityLabel: title,
                                  accessibilityIdentifier: "deadcells.workshop.\(rule.id)",
                                  width: theme.inlineFieldWidth, enabled: !isBusy, onCommit: { completion in
            guard completion.changed else { return completion.text }
            let candidate = completion.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard rule.parseNumber(candidate) != nil else {
                return completion.rejected(message: localization.string(rangeKey, arguments: [min, max]))
            }
            return candidate
        })
    }

    private func receiptPanel(_ folder: URL) -> some View {
        TrainerSaveEditorReceiptPanel(title: text("deadcells.workshop.lastExport"),
                                     maintenanceWarning: nil, namingWarning: nil) {
            HStack {
                Text(folder.path).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                Spacer()
                TrainerSecondaryActionButton(title: text("deadcells.workshop.showExport"), widthRole: .sheet) {
                    NSWorkspace.shared.activateFileViewerSelecting([folder])
                }
            }
        }
    }

    private func text(_ key: String) -> String { localization.string(key) }

    private var canExport: Bool {
        guard backendReady, !isBusy, let catalog, let changes = draft.changes(for: catalog) else { return false }
        return !changes.isEmpty
    }

    private func chooseArchive() {
        let panel = NSOpenPanel()
        panel.title = text("deadcells.workshop.chooseSource")
        panel.message = text("deadcells.workshop.sourcePrompt")
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url { onRead(url) }
    }

    private func chooseDestination() {
        guard backendReady, !isBusy, let catalog, let changes = draft.changes(for: catalog),
              !changes.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.title = text("deadcells.workshop.export")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let destination = panel.url {
            onExport(URL(fileURLWithPath: catalog.sourcePath), destination, changes)
        }
    }
}
