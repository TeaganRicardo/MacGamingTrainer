import SwiftUI
import TrainerCore

struct HadesSaveRecoveryView: View {
    @ObservedObject var model: HadesSaveEditorModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    private func text(_ key: String, _ arguments: [String] = []) -> String {
        localization.string("hades.saveEditor.recovery." + key, arguments: arguments)
    }

    var body: some View {
        TrainerSheetScaffold(title: text("title"), icon: TrainerSemanticIcon.Tool.saveManagement, width: 660) {
            if model.busy { TrainerLoadingIndicator() }
        } content: {
            TrainerSaveEditorRecoveryBanner(
                message: localization.localized("host.saveEditor.recovery"),
                recoveryPath: model.recoveryPath, unresolved: model.recoveryUnresolved
            )
            if !model.canWriteRecovery && !model.busy && !model.repairUnconfirmed {
                TrainerSaveEditorFailureBanner(
                    failures: [TrainerTextToken(key: "hades.saveEditor.error.recoveryPendingEdits")],
                    topPadding: 0, bottomPadding: 0
                )
            }
            if let error = model.recovery.failure, !model.repairUnconfirmed {
                TrainerSaveEditorFailureBanner(failures: [error], topPadding: 0, bottomPadding: 0)
            }
            if let plan = model.unconfirmedRepair {
                TrainerSaveEditorFailureBanner(
                    failures: [TrainerTextToken(key: "hades.saveEditor.recovery.unconfirmed")],
                    topPadding: 0, bottomPadding: 0
                )
                files(plan)
                Text(text("expectedDigest", [plan.sourceSHA256])).font(.caption.monospaced()).textSelection(.enabled)
            } else if let receipt = model.recovery.receipt {
                TrainerSaveEditorReceiptPanel(
                    title: text("verified"),
                    maintenanceWarning: receipt.maintenanceWarning,
                    namingWarning: receipt.namingWarning
                ) {
                    files(receipt.plan)
                    Text(text("installed", [receipt.plan.sourceSHA256])).font(.caption.monospaced()).textSelection(.enabled)
                    Text(text("backupReceipt", [receipt.previousSnapshotID])).font(.callout)
                    Text(text("wholeSetRestore")).font(.callout)
                }
                Text(text("openAgain")).font(.callout)
            } else if let plan = model.repairPlan {
                files(plan)
                Text(text("sourceDigest", [plan.sourceSHA256])).font(.caption.monospaced()).textSelection(.enabled)
                Text(text("targetDigest", [plan.targetSHA256])).font(.caption.monospaced()).textSelection(.enabled)
                Text(text("confirmBody")).font(.callout)
            } else {
                picker("source", options: model.sources,
                       selection: Binding(get: { model.recovery.sourceID }, set: model.selectRepairSource))
                if model.snapshotID == nil {
                    Text(text("backupSourceHint")).font(.callout)
                }
                picker("target", options: model.repairTargets,
                       selection: Binding(get: { model.recovery.targetID }, set: model.selectRepairTarget))
            }
        } footer: {
            HStack {
                TrainerSecondaryActionButton(
                    title: localization.localized(model.recovery.receipt == nil ? "host.cancel" : "host.done"),
                    enabled: !model.busy, widthRole: .sheet, action: { dismiss() }
                )
                Spacer()
                if model.repairUnconfirmed {
                    TrainerSecondaryActionButton(title: text("acknowledgeReview"),
                                                 enabled: !model.busy && !model.recoveryUnresolved,
                                                 widthRole: .sheet, action: model.acknowledgeRepairReview)
                } else if model.repairPlan != nil {
                    TrainerSecondaryActionButton(title: text("changeSelection"), enabled: !model.busy,
                                                 widthRole: .sheet, action: model.resetRepairPlan)
                    TrainerPrimaryActionButton(title: text("confirm"), enabled: model.canChooseRepair && !model.recoveryUnresolved,
                                               widthRole: .sheet, action: model.confirmRepair)
                } else if model.recovery.receipt == nil {
                    TrainerPrimaryActionButton(title: text("preview"), enabled: model.canPreviewRepair,
                                               widthRole: .sheet, action: model.previewRepair)
                }
            }
        }
        .interactiveDismissDisabled(model.busy)
    }

    private func picker(_ role: String, options: [HadesSaveFile], selection: Binding<String>) -> some View {
        let enabled = model.canChooseRepair && !options.isEmpty
        return HStack(spacing: theme.compactControlSpacing) {
            Text(text(role))
            Spacer()
            Picker(text(role), selection: selection) {
                Text(text("choose." + role)).tag("")
                ForEach(options) { file in
                    Text(file.id).tag(file.id)
                }
            }
            .labelsHidden()
            .trainerPicker(.form, state: enabled ? .interactive : .unavailable)
            .disabled(!enabled)
        }
    }

    @ViewBuilder
    private func files(_ plan: TrainerSaveRecoveryPlan) -> some View {
        Text(text("sourceLine", [plan.source.id])).textSelection(.enabled)
        if let snapshot = plan.snapshotID {
            Text(text("snapshot", [snapshot])).textSelection(.enabled)
        }
        Text(text("targetLine", [plan.target.id])).textSelection(.enabled)
    }
}
