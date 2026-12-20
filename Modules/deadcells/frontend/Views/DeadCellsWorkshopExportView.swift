import AppKit
import SwiftUI
import TrainerCore

struct DeadCellsWorkshopExportView: View {
    let backendReady: Bool
    let isBusy: Bool
    let catalog: DeadCellsWorkshopCatalog?
    let receipt: DeadCellsWorkshopReceipt?
    let preview: DeadCellsWorkshopPreview?
    let failure: TrainerTextToken?
    let onRead: (URL) -> Void
    let onPreview: (URL, [String: DeadCellsWorkshopValue]) -> Void
    let onExport: (URL, URL, [String: DeadCellsWorkshopValue]) -> Void

    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @Environment(\.trainerCloseToolWindow) private var closeWindow
    @State private var draft = DeadCellsWorkshopDraft()
    @State private var draftGeneration: UInt64 = 0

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
                    let report = matchingReport(for: catalog)
                    if let report {
                        Text(localization.string("deadcells.workshop.previewedRules",
                                                 arguments: [String(report.changed.count)]))
                            .foregroundStyle(.secondary)
                    }
                    ruleList(catalog, report: report)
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
                                             enabled: !draft.isEmpty && !isBusy, widthRole: .sheet, action: resetDraft)
                Spacer()
                TrainerSecondaryActionButton(title: text("host.done"), enabled: !isBusy, widthRole: .sheet) {
                    closeWindow?()
                }
                TrainerSecondaryActionButton(title: text("deadcells.workshop.preview"),
                                             enabled: canSubmit, widthRole: .sheet, action: previewEdits)
                    .accessibilityIdentifier("deadcells.workshop.preview")
                TrainerPrimaryActionButton(title: text("deadcells.workshop.export"),
                                           enabled: canSubmit, widthRole: .sheet, action: chooseDestination)
                    .accessibilityIdentifier("deadcells.workshop.export")
            }
        }
        .trainerDismissTextEditingOnClickAway()
        .environment(\.trainerDraftGeneration, draftGeneration)
        .onChange(of: catalog) { resetDraft() }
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

    private func ruleList(_ catalog: DeadCellsWorkshopCatalog, report: DeadCellsWorkshopPreview.Report?) -> some View {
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
                                    ruleRow(rule, report: report)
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

    private func ruleRow(_ rule: DeadCellsWorkshopRule, report: DeadCellsWorkshopPreview.Report?) -> some View {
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
                integerField(rule, title: title, defaultText: String(value), min: minimum, max: maximum)
            case .percent(let percent):
                percentField(rule, percent: percent, title: title, report: report)
            }
        }
    }

    private func numberBinding(_ rule: DeadCellsWorkshopRule, defaultText: String) -> Binding<String> {
        Binding(get: { draft.numbers[rule.id] ?? defaultText }, set: { value in
            draft.numbers[rule.id] = value == defaultText ? nil : value
        })
    }

    private func integerField(_ rule: DeadCellsWorkshopRule, title: String, defaultText: String,
                              min: Int, max: Int) -> some View {
        let binding = numberBinding(rule, defaultText: defaultText)
        return TrainerNumberField(numeric: .count(basis: rule.id), text: binding,
                                  accessibilityLabel: title,
                                  accessibilityIdentifier: "deadcells.workshop.\(rule.id)",
                                  width: theme.inlineFieldWidth, enabled: !isBusy, onCommit: { completion in
            guard completion.changed else { return completion.text }
            let candidate = completion.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard rule.parseNumber(candidate) != nil else {
                let message = localization.string("deadcells.workshop.integerRange", arguments: [String(min), String(max)])
                return completion.rejected(message: message)
            }
            return candidate
        })
    }

    private func percentField(_ rule: DeadCellsWorkshopRule, percent: DeadCellsWorkshopRule.Percent,
                              title: String, report: DeadCellsWorkshopPreview.Report?) -> some View {
        let input = percent.input
        let binding = numberBinding(rule, defaultText: input.editable(percent.value))
        let explanation = localization.string("deadcells.workshop.percentMeaning.\(percent.meaning.rawValue)",
                                              arguments: [input.display(percent.value)])
        let range = localization.string("deadcells.workshop.percentRange", arguments: percent.rangeLabels)
        let label = localization.string("deadcells.workshop.percentAccessibility", arguments: [title])
        return VStack(alignment: .trailing, spacing: TrainerTheme.inlinePairSpacing) {
            HStack(spacing: TrainerTheme.inlinePairSpacing) {
                if let inputText = draft.numbers[rule.id], let value = rule.parseNumber(inputText),
                   value != rule.defaultValue {
                    Text(text("deadcells.workshop.edited")).font(.caption).foregroundStyle(.secondary)
                }
                TrainerNumberField(numeric: .percent(input), text: binding,
                                   accessibilityLabel: label,
                                   accessibilityIdentifier: "deadcells.workshop.\(rule.id)",
                                   width: theme.occurrenceFieldWidth, enabled: !isBusy, onCommit: { completion in
                    guard completion.changed else { return completion.text }
                    do {
                        return input.editable(try input.parse(completion.text))
                    } catch TrainerPercentField.InputError.legacyFactor(let replacement) {
                        let message = localization.string("deadcells.workshop.percentLegacyFactor",
                                                          arguments: [replacement])
                        return completion.rejected(message: message)
                    } catch {
                        return completion.rejected(message: range)
                    }
                })
                .accessibilityHint(Text(explanation + " " + range))
                Text("%").foregroundStyle(.secondary).accessibilityHidden(true)
            }
            if let example = report?.examples[rule.id], let count = report?.changed[rule.id] {
                Text(localization.string("deadcells.workshop.previewExample", arguments: [
                    exampleLabel(example.before, meaning: percent.meaning),
                    exampleLabel(example.after, meaning: percent.meaning), String(count),
                ]))
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .help(explanation + " " + range)
    }

    private func exampleLabel(_ value: String, meaning: DeadCellsWorkshopRule.Percent.Meaning) -> String {
        guard meaning == .chance, let number = Double(value) else { return value }
        return number.formatted(.percent.precision(.significantDigits(1...15)))
    }

    private func receiptPanel(_ receipt: DeadCellsWorkshopReceipt) -> some View {
        TrainerSaveEditorReceiptPanel(title: text("deadcells.workshop.lastExport"),
                                     maintenanceWarning: nil, namingWarning: nil) {
            VStack(alignment: .leading, spacing: TrainerTheme.inlinePairSpacing) {
                Text(localization.string("deadcells.workshop.exportedRules", arguments: [String(receipt.ruleCount)]))
                    .foregroundStyle(.secondary)
                HStack {
                    Text(receipt.folder.path).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    Spacer()
                    TrainerSecondaryActionButton(title: text("deadcells.workshop.showExport"), widthRole: .sheet) {
                        NSWorkspace.shared.activateFileViewerSelecting([receipt.folder])
                    }
                }
            }
        }
    }

    private func text(_ key: String) -> String { localization.string(key) }

    private var canSubmit: Bool {
        guard backendReady, !isBusy, let catalog, let changes = draft.changes(for: catalog) else { return false }
        return !changes.isEmpty
    }

    private func matchingReport(for catalog: DeadCellsWorkshopCatalog) -> DeadCellsWorkshopPreview.Report? {
        guard let preview, preview.report.sourcePath == catalog.sourcePath,
              preview.edits == draft.changes(for: catalog) else { return nil }
        return preview.report
    }

    private func resetDraft() {
        draft = DeadCellsWorkshopDraft()
        draftGeneration += 1
    }

    private func previewEdits() {
        guard backendReady, !isBusy, let catalog, let changes = draft.changes(for: catalog),
              !changes.isEmpty else { return }
        onPreview(URL(fileURLWithPath: catalog.sourcePath), changes)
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
