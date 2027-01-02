import SwiftUI

struct TrainerSaveRetentionSettings: View {
    private static let bytesPerMiB = 1024 * 1024

    let model: TrainerSaveManagerModel
    @Binding var isPresented: Bool
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @State private var count = ""
    @State private var mebibytes = ""
    @State private var displayedBudget = ""
    @State private var editing: Set<String> = []
    // Inventory refresh must not resign a focused native editor and its draft.
    @State private var saving = false

    private var values: (Int, Int)? {
        guard let count = Int(count), (1...10000).contains(count) else { return nil }
        let limits = TrainerSaveManagerModel.retentionByteRange
        // Whole MiB are a display unit. A count-only edit or Escape must
        // preserve the exact observed byte budget, including a partial MiB.
        if mebibytes == displayedBudget {
            guard let bytes = model.retention?.maxBytes, limits.contains(bytes) else { return nil }
            return (count, bytes)
        }
        guard let mib = Int(mebibytes), (1...(limits.upperBound / Self.bytesPerMiB)).contains(mib) else { return nil }
        return (count, mib * Self.bytesPerMiB)
    }

    private var canSave: Bool {
        isPresented && !model.busy && !saving && values != nil && model.retention?.writtenByNewerVersion == false
    }

    private func onClose() {
        guard !model.busy, !saving else { return }
        isPresented = false
    }

    private var floorHelp: String {
        localization.localized("host.save.retention.floor")
    }

    private var invalidHelp: String? {
        values == nil ? localization.localized("host.save.retention.invalid") : nil
    }

    private var inputHelp: String {
        [invalidHelp, floorHelp].compactMap { $0 }.joined(separator: "\n")
    }

    var body: some View {
        TrainerSheetScaffold(title: localization.localized("host.save.retention.title"), icon: TrainerSemanticIcon.Tool.retention, width: 500) {
            EmptyView()
        } content: {
            VStack(alignment: .leading, spacing: theme.sheetSpacing) {
                Text(localization.localized("host.save.retention.rule"))
                    .font(.callout)
                HStack {
                    Text(localization.localized("host.save.retention.count"))
                    Spacer()
                    TrainerNumberField(text: $count, placeholder: "host.save.retention.count",
                        accessibilityLabel: localization.localized("host.save.retention.count"),
                        width: theme.resourceFieldWidth,
                        enabled: !saving, onEditingChanged: { setEditing("count", $0) })
                }
                .help(inputHelp)
                HStack {
                    Text(localization.localized("host.save.retention.bytes"))
                    Spacer()
                    TrainerNumberField(text: $mebibytes, placeholder: "host.save.retention.bytes",
                        accessibilityLabel: localization.localized("host.save.retention.bytes"),
                        width: theme.resourceFieldWidth,
                        enabled: !saving, onEditingChanged: { setEditing("bytes", $0) })
                }
                .help(inputHelp)
                if let invalidHelp {
                    Text(invalidHelp)
                        .font(.caption)
                        .foregroundStyle(theme.warning)
                }
                if !model.error.isEmpty {
                    Text(localization.presentation(model.error, arguments: model.errorArguments))
                        .font(.caption)
                        .foregroundStyle(theme.warning)
                        .textSelection(.enabled)
                }
            }
        } footer: {
            HStack {
                Spacer()
                TrainerSecondaryActionButton(title: localization.localized("host.cancel"), enabled: !model.busy && !saving,
                                             widthRole: .sheet, role: .cancel, action: onClose)
                TrainerPrimaryActionButton(title: localization.localized("host.save.retention.save"), enabled: canSave, widthRole: .sheet) {
                    guard canSave, let values else { return }
                    saving = true
                    model.configureRetention(maxCount: values.0, maxBytes: values.1) { success in
                        saving = false
                        if success { isPresented = false }
                    }
                }
                .help(invalidHelp ?? "")
            }
        }
        .onAppear(perform: refreshDrafts)
        .onChange(of: model.retention) { _, _ in refreshDrafts() }
        .interactiveDismissDisabled(model.busy || saving)
        .trainerSheetEscape(enabled: !model.busy && !saving, perform: onClose)
    }

    private func setEditing(_ field: String, _ active: Bool) {
        if active { editing.insert(field) } else { editing.remove(field) }
        if field == "bytes", !active, mebibytes == displayedBudget, let policy = model.retention {
            showBudget(policy.maxBytes)
        }
    }

    private func showBudget(_ bytes: Int) {
        // Positive byte counts can extend to Int.max in a future observation.
        displayedBudget = String(1 + (bytes - 1) / Self.bytesPerMiB)
        mebibytes = displayedBudget
    }

    private func refreshDrafts() {
        guard let policy = model.retention else { return }
        if !editing.contains("count") { count = String(policy.maxCount) }
        if !editing.contains("bytes") { showBudget(policy.maxBytes) }
    }
}
