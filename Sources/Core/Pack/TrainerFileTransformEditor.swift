import AppKit
import SwiftUI

struct TrainerFileTransformEditor: View {
    let tool: GamePackWorkbench.Management.FileTransform
    let backendReady: Bool
    let isBusy: Bool
    let catalog: TrainerFileTransformCatalog?
    let receipt: TrainerFileTransformReceipt?
    let preview: TrainerFileTransformPreview?
    let failure: TrainerTextToken?
    let onRead: (URL) -> Void
    let onPreview: (URL, [String: TrainerFileTransformValue]) -> Void
    let onExport: (URL, URL, [String: TrainerFileTransformValue]) -> Void

    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @Environment(\.trainerCloseToolWindow) private var closeWindow
    @State private var draft = TrainerFileTransformDraft()
    @State private var draftGeneration: UInt64 = 0
    @State private var exportFolderUnavailable = false

    var body: some View {
        TrainerSheetScaffold(title: text(tool.key("title")),
                             icon: .declared(tool.icon), width: 680, minimumWidth: 480) {
            if isBusy { TrainerLoadingIndicator() }
        } content: {
            VStack(alignment: .leading, spacing: theme.sectionSpacing) {
                Text(text(tool.key("explanation")))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                TrainerSaveEditorFailureBanner(failures: failure.map { [$0] } ?? [])
                sourceRow.trainerGroupedRows()
                if let catalog, !catalog.rules.isEmpty {
                    let report = matchingReport(for: catalog)
                    if let report {
                        Text(localization.string(tool.key("previewedRules"),
                                                 arguments: [String(report.changed.count)]))
                            .foregroundStyle(.secondary)
                    }
                    ruleList(catalog, report: report)
                } else {
                    TrainerEmptyState(text: text(catalog == nil ? tool.key("noSource")
                                                : tool.key("empty")))
                        .frame(maxWidth: .infinity)
                }
                if let receipt { receiptPanel(receipt) }
            }
        } footer: {
            HStack {
                TrainerSecondaryActionButton(title: text(tool.key("reset")),
                                             enabled: !draft.isEmpty && !isBusy, widthRole: .sheet, action: resetDraft)
                Spacer()
                TrainerSecondaryActionButton(title: text("host.done"), enabled: !isBusy, widthRole: .sheet) {
                    closeWindow?()
                }
                TrainerSecondaryActionButton(title: text(tool.key("preview")),
                                             enabled: canSubmit, widthRole: .sheet, action: previewEdits)
                    .accessibilityIdentifier(tool.key("preview"))
                TrainerPrimaryActionButton(title: text(tool.key("export")),
                                           enabled: canSubmit, widthRole: .sheet, action: chooseDestination)
                    .accessibilityIdentifier(tool.key("export"))
            }
        }
        .trainerDismissTextEditingOnClickAway()
        .environment(\.trainerDraftGeneration, draftGeneration)
        .onChange(of: catalog) { resetDraft() }
        .alert(text("host.fileTransform.folderUnavailable"), isPresented: $exportFolderUnavailable) {}
    }

    private var sourceRow: some View {
        TrainerLabeledControlRow(title: text(tool.key("source")), icon: TrainerSemanticIcon.Tool.saveFolder,
                                 tint: theme.inactive, emphasized: false) {
            if let catalog {
                Text(catalog.sourcePath)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(catalog.sourcePath)
            }
            TrainerSecondaryActionButton(title: text(tool.key("chooseSource")),
                                         enabled: backendReady && !isBusy, widthRole: .sheet, action: chooseArchive)
        }
    }

    private func ruleList(_ catalog: TrainerFileTransformCatalog, report: TrainerFileTransformPreview.Report?) -> some View {
        let categoryOrder = tool.categories.map(\.id)
        let groups = Dictionary(grouping: catalog.rules, by: \.category)
        let categories = categoryOrder.filter { groups[$0] != nil }
            + groups.keys.filter { !categoryOrder.contains($0) }.sorted()
        return ScrollView {
            // Native number fields own their unfinished edit until commit.
            // Scrolling a category offscreen must not dismantle its fields.
            VStack(alignment: .leading, spacing: theme.pageSpacing) {
                ForEach(categories, id: \.self) { category in
                    if let rules = groups[category] {
                        TrainerSection(
                            title: text(tool.categories.first { $0.id == category }?.title ?? category),
                            icon: tool.categories.first { $0.id == category }.map { .declared($0.icon) } ?? .controls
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

    private func ruleRow(_ rule: TrainerFileTransformRule, report: TrainerFileTransformPreview.Report?) -> some View {
        let title = text(rule.titleKey)
        return TrainerLabeledControlRow(title: title, icon: (tool.ruleIcons[rule.id] ?? tool.categories.first { $0.id == rule.category }?.icon).map(TrainerSemanticIcon.declared) ?? .controls,
                                       tint: theme.inactive, emphasized: false) {
            switch rule.control {
            case .toggle(let value):
                TrainerToggleControl(title: title, isOn: draft.toggles[rule.id] ?? value,
                                     enabled: !isBusy, onChange: { next in
                    draft.toggles[rule.id] = next == value ? nil : next
                })
                .accessibilityIdentifier(tool.key("\(rule.id)"))
            case .integer(let value, let minimum, let maximum):
                integerField(rule, defaultText: String(value), min: minimum, max: maximum)
            case .percent(let percent):
                percentField(rule, percent: percent, report: report)
            }
        }
    }

    private func numberBinding(_ rule: TrainerFileTransformRule, defaultText: String) -> Binding<String> {
        Binding(get: { draft.numbers[rule.id] ?? defaultText }, set: { value in
            draft.numbers[rule.id] = value == defaultText ? nil : value
        })
    }

    private func integerField(_ rule: TrainerFileTransformRule, defaultText: String,
                              min: Int, max: Int) -> some View {
        let binding = numberBinding(rule, defaultText: defaultText)
        return TrainerNumberField(numeric: .count(basis: rule.id), text: binding,
                                  accessibilityIdentifier: tool.key("\(rule.id)"),
                                  width: theme.inlineFieldWidth, enabled: !isBusy, onCommit: { completion in
            guard completion.changed else { return completion.text }
            guard min <= max else { return completion.text }
            let bounds = min...max
            guard let value = TrainerCountField.integer(completion.text, bounds: bounds) else {
                return completion.rejected(TrainerCountField.rejection(bounds), localization: localization)
            }
            return String(value)
        })
    }

    private func percentField(_ rule: TrainerFileTransformRule, percent: TrainerFileTransformRule.Percent,
                              report: TrainerFileTransformPreview.Report?) -> some View {
        let input = percent.input
        let binding = numberBinding(rule, defaultText: input.editable(percent.value))
        let explanation = localization.string(tool.key("percentMeaning.\(percent.meaning.rawValue)"),
                                              arguments: [input.display(percent.value)])
        let range = TrainerTextToken(key: tool.key("percentRange"), arguments: percent.rangeLabels)
        return VStack(alignment: .trailing, spacing: TrainerTheme.inlinePairSpacing) {
            HStack(spacing: TrainerTheme.inlinePairSpacing) {
                if let inputText = draft.numbers[rule.id], let value = rule.parseNumber(inputText),
                   value != rule.defaultValue {
                    Text(text(tool.key("edited"))).font(.caption).foregroundStyle(.secondary)
                }
                TrainerNumberField(numeric: .percent(input), text: binding,
                                   accessibilityIdentifier: tool.key("\(rule.id)"),
                                   width: theme.occurrenceFieldWidth, enabled: !isBusy, onCommit: { completion in
                    guard completion.changed else { return completion.text }
                    do {
                        return input.editable(try input.parse(completion.text))
                    } catch TrainerPercentField.InputError.legacyFactor(let replacement) {
                        let message = TrainerTextToken(key: tool.key("percentLegacyFactor"), arguments: [replacement])
                        return completion.rejected(message, localization: localization)
                    } catch {
                        return completion.rejected(range, localization: localization)
                    }
                })
                Text("%").foregroundStyle(.secondary)
            }
            if let example = report?.examples[rule.id], let count = report?.changed[rule.id] {
                Text(localization.string(tool.key("previewExample"), arguments: [
                    exampleLabel(example.before, meaning: percent.meaning),
                    exampleLabel(example.after, meaning: percent.meaning), String(count),
                ]))
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .help(explanation + " " + localization.string(range))
    }

    private func exampleLabel(_ value: String, meaning: TrainerFileTransformRule.Percent.Meaning) -> String {
        guard meaning == .chance, let number = Double(value) else { return value }
        return number.formatted(.percent.precision(.significantDigits(1...15)))
    }

    private func receiptPanel(_ receipt: TrainerFileTransformReceipt) -> some View {
        TrainerSaveEditorReceiptPanel(title: text(tool.key("lastExport")),
                                     maintenanceWarning: nil, namingWarning: nil) {
            VStack(alignment: .leading, spacing: TrainerTheme.inlinePairSpacing) {
                Text(localization.string(tool.key("exportedRules"), arguments: [String(receipt.ruleCount)]))
                    .foregroundStyle(.secondary)
                HStack {
                    Text(receipt.folder.path).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    Spacer()
                    TrainerSecondaryActionButton(title: text("host.showInFinder"), widthRole: .sheet) {
                        guard let folder = receipt.currentFolder else { exportFolderUnavailable = true; return }
                        NSWorkspace.shared.activateFileViewerSelecting([folder])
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

    private func matchingReport(for catalog: TrainerFileTransformCatalog) -> TrainerFileTransformPreview.Report? {
        guard let preview, preview.report.sourcePath == catalog.sourcePath,
              preview.edits == draft.changes(for: catalog) else { return nil }
        return preview.report
    }

    private func resetDraft() {
        draft = TrainerFileTransformDraft()
        draftGeneration += 1
    }

    private func previewEdits() {
        guard backendReady, !isBusy, let catalog, let changes = draft.changes(for: catalog),
              !changes.isEmpty else { return }
        onPreview(URL(fileURLWithPath: catalog.sourcePath), changes)
    }

    private func chooseArchive() {
        let panel = NSOpenPanel()
        panel.title = text(tool.key("chooseSource"))
        panel.message = text(tool.key("sourcePrompt"))
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url { onRead(url) }
    }

    private func chooseDestination() {
        guard backendReady, !isBusy, let catalog, let changes = draft.changes(for: catalog),
              !changes.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.title = text(tool.key("export"))
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let destination = panel.url {
            onExport(URL(fileURLWithPath: catalog.sourcePath), destination, changes)
        }
    }
}
