import AppKit
import SwiftUI
import TrainerCore

struct DeadCellsWorkshopExportView: View {
    let backendReady: Bool
    let isBusy: Bool
    let receipt: URL?
    let failure: TrainerTextToken?
    let onExport: (URL, URL, Double) -> Void

    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @Environment(\.trainerCloseToolWindow) private var closeWindow
    @State private var archive: URL?
    @State private var healthText = "1"

    var body: some View {
        TrainerSheetScaffold(title: text("deadcells.workshop.title"),
                             icon: TrainerSemanticIcon.Concept.controls, width: 580, minimumWidth: 460) {
            if isBusy { TrainerLoadingIndicator() }
        } content: {
            VStack(alignment: .leading, spacing: theme.sectionSpacing) {
                Text(text("deadcells.workshop.explanation"))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                TrainerSaveEditorFailureBanner(failures: failure.map { [$0] } ?? [])
                VStack(spacing: 0) {
                    sourceRow
                    Divider()
                    healthRow
                }
                .trainerGroupedRows()
                if let receipt { receiptPanel(receipt) }
            }
        } footer: {
            HStack {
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
    }

    private var sourceRow: some View {
        TrainerLabeledControlRow(title: text("deadcells.workshop.source"), icon: TrainerSemanticIcon.Tool.saveFolder,
                                 tint: theme.inactive, emphasized: false) {
            if let archive {
                Text(archive.path)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(archive.path)
            }
            TrainerSecondaryActionButton(title: text("deadcells.workshop.chooseSource"),
                                         enabled: !isBusy, widthRole: .sheet, action: chooseArchive)
        }
    }

    private var healthRow: some View {
        let title = text("deadcells.workshop.startingHealth")
        return TrainerLabeledControlRow(title: title, icon: TrainerSemanticIcon.Concept.vitality,
                                       tint: theme.inactive, emphasized: false) {
            TrainerNumberField(text: $healthText, accessibilityLabel: title,
                               accessibilityIdentifier: "deadcells.workshop.healthMultiplier",
                               width: theme.inlineFieldWidth, enabled: !isBusy, onCommit: { completion in
                guard completion.changed else { return completion.text }
                let candidate = completion.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard healthMultiplier(candidate) != nil else {
                    return completion.rejected(message: text("deadcells.workshop.invalidHealth"))
                }
                return candidate
            })
        }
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

    private func healthMultiplier(_ text: String) -> Double? {
        guard let value = Double(text), (0.25 ... 20).contains(value) else { return nil }
        return value
    }

    private var canExport: Bool {
        guard let multiplier = healthMultiplier(healthText) else { return false }
        return backendReady && !isBusy && archive != nil && multiplier != 1
    }

    private func chooseArchive() {
        let panel = NSOpenPanel()
        panel.title = text("deadcells.workshop.chooseSource")
        panel.message = text("deadcells.workshop.sourcePrompt")
        panel.canChooseDirectories = false
        if panel.runModal() == .OK { archive = panel.url }
    }

    private func chooseDestination() {
        guard canExport, let archive, let multiplier = healthMultiplier(healthText) else { return }
        let panel = NSOpenPanel()
        panel.title = text("deadcells.workshop.export")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let destination = panel.url {
            onExport(archive, destination, multiplier)
        }
    }
}
