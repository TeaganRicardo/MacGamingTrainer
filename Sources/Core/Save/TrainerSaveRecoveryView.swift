import SwiftUI

package struct TrainerSaveRecoveryView<Model: TrainerRecoverableSaveDocument>: View {
    @ObservedObject private var model: Model
    @Binding private var showingRecovery: Bool
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @Environment(\.trainerToolWindows) private var toolWindows

    package init(model: Model, showingRecovery: Binding<Bool>) {
        self.model = model
        self._showingRecovery = showingRecovery
    }

    private func text(_ key: String, _ arguments: [String] = []) -> String {
        localization.string("host.saveEditor.recovery." + key, arguments: arguments)
    }

    private func close() {
        guard showingRecovery, !model.busy else { return }
        model.resetRepairPlan()
        showingRecovery = false
    }

    package var body: some View {
        // A native control can outlive its sheet or a particular preview.
        let active = { showingRecovery && !model.busy }
        let selection = model.recovery.id
        let choosing = {
            active() && selection == model.recovery.id && model.repairPlan == nil
                && model.repairReceipt == nil && !model.repairUnconfirmed
        }
        TrainerSheetScaffold(title: text("title"), icon: TrainerSemanticIcon.Tool.saveManagement, width: 660) {
            if model.busy { TrainerLoadingIndicator() }
        } content: {
            TrainerSaveEditorRecoveryBanner(
                message: localization.localized("host.saveEditor.recovery"),
                recoveryPath: model.recoveryPath, unresolved: model.recoveryUnresolved
            )
            if !model.canWriteRecovery && !model.busy && !model.repairUnconfirmed {
                TrainerSaveEditorFailureBanner(
                    failures: [TrainerTextToken(key: "host.saveEditor.error.recoveryPendingEdits")],
                    topPadding: 0, bottomPadding: 0
                )
            }
            if let error = model.recovery.failure, !model.repairUnconfirmed, model.recoveryInventoryFailure == nil {
                TrainerSaveEditorFailureBanner(failures: [error], topPadding: 0, bottomPadding: 0)
            }
            if let plan = model.unconfirmedRepair {
                TrainerSaveEditorFailureBanner(
                    failures: [TrainerTextToken(key: "host.saveEditor.recovery.unconfirmed")],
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
                    let title = text("backupReceipt", [receipt.previousSnapshotID])
                    if let management = toolWindows.saveManagement {
                        Button(title) {
                            guard active() else { return }
                            management.open(receipt.previousSnapshotID)
                        }
                        .buttonStyle(.link)
                        .disabled(model.busy || !management.canOpen())
                        .accessibilityIdentifier("trainer.save.revealRecoveryBackup")
                    } else {
                        Text(title).font(.callout)
                    }
                    Text(text("wholeSetRestore")).font(.callout)
                }
                Text(text("openAgain")).font(.callout)
            } else if let error = model.recoveryInventoryFailure {
                TrainerSaveEditorFailureBanner(failures: [error], topPadding: 0, bottomPadding: 0)
            } else if let plan = model.repairPlan {
                files(plan)
                Text(text("sourceDigest", [plan.sourceSHA256])).font(.caption.monospaced()).textSelection(.enabled)
                Text(text("targetDigest", [plan.targetSHA256])).font(.caption.monospaced()).textSelection(.enabled)
                Text(text("confirmBody")).font(.callout)
            } else {
                picker("source", options: model.recoverySources, selection: Binding(
                    get: { model.recovery.sourceID },
                    set: { if choosing() { model.selectRepairSource($0) } }
                ))
                if model.snapshotID == nil {
                    Text(text("backupSourceHint")).font(.callout)
                    if let management = toolWindows.saveManagement {
                        Button(localization.localized("host.saveManagement")) {
                            guard choosing() else { return }
                            management.open(nil)
                        }
                        .disabled(model.busy || !management.canOpen())
                        .accessibilityIdentifier("trainer.save.openRecoveryManagement")
                    }
                }
                picker("target", options: model.recoveryTargets, selection: Binding(
                    get: { model.recovery.targetID },
                    set: { if choosing() { model.selectRepairTarget($0) } }
                ))
            }
        } footer: {
            HStack {
                Spacer()
                if model.recovery.receipt == nil {
                    TrainerSecondaryActionButton(title: localization.localized("host.cancel"),
                                                 enabled: !model.busy, widthRole: .sheet, role: .cancel, action: close)
                } else {
                    TrainerPrimaryActionButton(title: localization.localized("host.done"),
                                               enabled: !model.busy, widthRole: .sheet, action: close)
                }
                if let pending = model.unconfirmedRepair {
                    TrainerSecondaryActionButton(title: text("acknowledgeReview"),
                                                 enabled: !model.busy && !model.recoveryUnresolved,
                                                 widthRole: .sheet) {
                        guard active(), model.unconfirmedRepair?.reviewID == pending.reviewID else { return }
                        model.acknowledgeRepairReview()
                    }
                } else if model.recoveryInventoryFailure != nil && model.repairReceipt == nil {
                    TrainerSecondaryActionButton(title: localization.localized("host.saveEditor.refreshFiles"),
                                                 enabled: !model.busy, widthRole: .sheet) {
                        guard choosing(), model.recoveryInventoryFailure != nil else { return }
                        model.refreshRecoveryInventory()
                    }
                } else if let plan = model.repairPlan {
                    Group {
                        TrainerSecondaryActionButton(title: text("changeSelection"), enabled: !model.busy,
                                                     widthRole: .sheet) {
                            guard active(), model.repairPlan?.reviewID == plan.reviewID else { return }
                            model.resetRepairPlan()
                        }
                        TrainerPrimaryActionButton(title: text("confirm"), enabled: model.canChooseRepair && !model.recoveryUnresolved,
                                                   widthRole: .sheet) {
                            guard active(), model.repairPlan?.reviewID == plan.reviewID else { return }
                            model.confirmRepair()
                        }
                    }
                    .id(plan.reviewID)
                } else if model.recovery.receipt == nil {
                    TrainerPrimaryActionButton(title: text("preview"), enabled: model.canPreviewRepair,
                                               widthRole: .sheet) {
                        guard choosing() else { return }
                        model.previewRepair()
                    }
                }
            }
        }
        .interactiveDismissDisabled(model.busy)
        .trainerSheetKeyboard(enabled: !model.busy,
                              onReturn: model.repairReceipt != nil ? close : nil,
                              onEscape: close)
    }

    private func picker(_ role: String, options: [TrainerSaveRecoveryFile], selection: Binding<String>) -> some View {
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
            .id(model.recovery.id)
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

package struct TrainerSaveRecoveryBar<Model: TrainerRecoverableSaveDocument>: View {
    @ObservedObject private var model: Model
    @Binding private var showingRecovery: Bool
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme

    package init(model: Model, showingRecovery: Binding<Bool>) {
        self.model = model
        self._showingRecovery = showingRecovery
    }

    @ViewBuilder
    package var body: some View {
        if !model.sourceIssues.isEmpty || !model.recoveryTargets.isEmpty || model.repairUnconfirmed {
            HStack(spacing: theme.sectionSpacing) {
                if !model.sourceIssues.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: theme.compactControlSpacing) {
                            ForEach(model.sourceIssues) { issue in
                                TrainerInlineNotice(color: theme.warning) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(issue.id).font(.caption.monospaced())
                                        Text(localization.string(issue.presentation))
                                            .font(.callout).fixedSize(horizontal: false, vertical: true)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                    }
                    .frame(maxHeight: model.sourceIssues.count == 1 ? 60 : 120)
                }
                if !model.recoveryTargets.isEmpty || model.repairUnconfirmed {
                    TrainerSecondaryActionButton(
                        title: localization.localized("host.saveEditor.recovery.title"), enabled: !model.busy, widthRole: .sheet
                    ) {
                        guard !showingRecovery, !model.busy else { return }
                        model.beginRepair()
                        showingRecovery = true
                    }
                }
            }
            .padding(.horizontal, theme.rowHorizontalPadding)
            .padding(.bottom, theme.inlineRowVerticalPadding)
        }
    }

}
