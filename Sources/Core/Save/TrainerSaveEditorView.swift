import AppKit
import SwiftUI

package struct TrainerSaveEditorView: View {
    @StateObject private var model: TrainerSaveEditorModel
    @State private var showingRecovery = false
    @State private var recoveryLifetime = UUID()
    @State private var retiredDraftsExpanded = false
    private let titleKey: String
    private let domainIcons: [String: TrainerSemanticIcon]

    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme

    @Environment(\.trainerCloseToolWindow) private var closeWindow
    @Environment(\.trainerToolWindows) private var toolWindows
    @Environment(\.dismiss) private var dismiss

    package init(model: TrainerSaveEditorModel, titleKey: String = "host.saveEditor.title",
                 domainIcons: [String: TrainerSemanticIcon] = [:]) {
        self.domainIcons = domainIcons
        _model = StateObject(wrappedValue: model)
        self.titleKey = titleKey
    }

    private func text(_ key: String) -> String {
        localization.localized(key)
    }

    private var hasReview: Bool { model.review.count > 0 }
    private var loadedSourceID: String { model.source?.id ?? "" }

    private var resultPhase: TrainerSaveEditorResultPhase {
        if model.workspaceID == nil {
            return model.busy || model.queryLoading ? .loading : .source
        }
        if model.rows.isEmpty {
            return model.queryLoading ? .loading : .empty
        }
        return .content
    }

    package var body: some View {
        let protectsDrafts = model.hasUnsavedDrafts
        VStack(spacing: 0) {
            // Only these controls cancel editing. Changing the entire window's
            // environment would also update every native field on first input.
            Group {
                headerBar
                Divider()
                documentBar
            }
            .environment(\.trainerSaveEditorDraftProtection, protectsDrafts)
            documentContext
            TrainerSaveRecoveryBar(model: model, showingRecovery: $showingRecovery)
            TrainerSaveEditorFailureBanner(
                failures: model.failures.keys.sorted().compactMap { model.failures[$0] }
            )
            TrainerSaveEditorRecoveryBanner(
                message: text("host.saveEditor.recovery"),
                recoveryPath: model.recoveryPath,
                unresolved: model.recoveryUnresolved
            )
            Divider()
            workbenchBar
            Divider()
            if !model.breadcrumbs.isEmpty { breadcrumbBar; Divider() }
            TrainerSaveEditorWorkspace(
                identity: model.baselineGeneration.map(AnyHashable.init)
                    ?? model.workspaceID.map(AnyHashable.init),
                hasReview: hasReview,
                busy: model.hasWorkspaceLock,
                showsPaging: model.offset > 0 || model.nextOffset < model.total
            ) {
                results
            } paging: {
                paging
            } review: {
                changes
            }
            if !model.retiredDrafts.isEmpty {
                Divider()
                retiredDrafts
            }
            VStack(spacing: 0) {
                if let receipt = model.receipt {
                    Divider()
                    applied(receipt).transition(.opacity)
                }
            }
            .animation(
                TrainerMotion.animation(.transientFeedback),
                value: model.receipt?.installedSHA256
            )
        }
        .trainerSaveEditorWindow(protectsDrafts: protectsDrafts)
        .animation(
            TrainerMotion.animation(.transientFeedback),
            value: model.failures.keys.sorted()
        )
        .animation(
            TrainerMotion.animation(.transientFeedback),
            value: model.recoveryPath
        )
        .onAppear { model.open(language: localization.language) }
        .onChange(of: localization.language) { _, value in model.setLanguage(value) }
        .onChange(of: model.search) { _, _ in model.searchChanged() }
        .onChange(of: Data(model.selectedSourceID.utf8)) { _, identifier in
            guard !identifier.isEmpty, !identifier.elementsEqual(loadedSourceID.utf8) else { return }
            if model.busy {
                if model.workspaceID != nil { model.selectedSourceID = loadedSourceID }
                return
            }
            guard model.sources.contains(where: { identifier.elementsEqual($0.id.utf8) }) else {
                model.selectedSourceID = loadedSourceID
                return
            }
            model.requestRead()
        }
        .confirmationDialog(text("host.saveEditor.readConfirm"), isPresented: .constant(model.confirmingRead),
                            presenting: model.readQuestion) { question in
            Button(text("host.saveEditor.read"), role: .destructive) { model.resolveRead(question.id, discard: true) }
            Button(text("host.cancel"), role: .cancel) { model.resolveRead(question.id, discard: false) }
        }
        .background(recoveryPresenter)
        .sheet(item: Binding(
            get: { model.editingRow },
            set: { [detailID = model.detailID] next in
                if next == nil, model.detailID == detailID, let current = model.editingRow {
                    model.discardDraft(current, workspace: model.workspaceID)
                }
            }
        )) { row in
            if row.editable {
                TrainerSaveJSONSheet(model: model, row: row, workspace: model.workspaceID, detailID: model.detailID)
                    .id(model.detailID)
                    .background(closeConfirmation(presented: model.confirmingClose))
            } else {
                TrainerSaveEvidenceSheet(row: row) { [detailID = model.detailID] in
                    guard detailID == model.detailID else { return }
                    model.dismissDetail()
                }
                .background(closeConfirmation(presented: model.confirmingClose))
            }
        }
        .background(closeConfirmation(presented: model.confirmingClose && model.editingRow == nil && !showingRecovery))
    }

    // A rapid reopen can otherwise enqueue two native sheets while AppKit
    // retires the first presenter. Replace just the presenter, keeping the
    // editor, its draft and keyboard focus alive.
    private var recoveryPresenter: some View {
        let lifetime = recoveryLifetime
        let presented = Binding(
            get: { showingRecovery && lifetime == recoveryLifetime },
            set: { if lifetime == recoveryLifetime { showingRecovery = $0 } }
        )
        return Color.clear.frame(width: 0, height: 0)
            .sheet(isPresented: presented, onDismiss: {
                guard lifetime == recoveryLifetime else { return }
                recoveryLifetime = UUID()
                model.resetRepairPlan()
                if model.repairReceipt != nil { model.refreshInventory() }
            }) {
                TrainerSaveRecoveryView(model: model, showingRecovery: presented)
                    .background(closeConfirmation(presented: model.confirmingClose))
            }
            .id(lifetime)
    }

    private func closeConfirmation(presented: Bool) -> some View {
        TrainerSaveEditorDiscardSheet(
            presented: presented,
            title: text("host.saveEditor.discardPrompt.title"),
            message: text("host.saveEditor.discardPrompt.message"),
            keep: text("host.saveEditor.discardPrompt.keep"),
            discard: text("host.saveEditor.discardPrompt.discard"),
            cancel: { model.resolveClose(discard: false) },
            confirm: { model.resolveClose(discard: true) }
        )
        .allowsHitTesting(false)
    }

    private var sourceOptions: [TrainerSaveEditorDocumentOption] {
        model.sources.map { .init(id: $0.id, title: $0.displayLabel) }
    }

    private var targetOptions: [TrainerSaveEditorDocumentOption] {
        model.targets.map { .init(id: $0.id, title: $0.displayLabel) }
    }

    private func requestCurrentSourceRead() {
        guard !model.busy, !loadedSourceID.isEmpty else { return }
        model.selectedSourceID = loadedSourceID
        model.requestRead()
    }

    private var headerBar: some View {
        let management = toolWindows.saveManagement
        return TrainerSaveEditorWindowHeader(
            title: localization.string(titleKey),
            subtitle: model.source.map { $0.snapshotId ?? $0.relativePath },
            busy: model.busy || model.queryLoading,
            refreshTitle: text("host.saveEditor.read"),
            refreshEnabled: !model.busy && model.loadedSourceListed,
            doneTitle: text("host.done"),
            doneEnabled: !model.busy,
            onRefresh: requestCurrentSourceRead,
            backupTitle: management == nil ? nil : text("host.saveManagement"),
            backupEnabled: !model.busy && management?.canOpen() == true,
            onBackups: management.map { action in
                { action.open(model.source?.snapshotId ?? model.snapshotID) }
            },
            onDone: {
                if let closeWindow { closeWindow() } else { dismiss() }
            }
        )
    }

    private var documentBar: some View {
        // AppKit can finish tracking an old menu after the same paths or
        // workspace IDs have been reported for a different document.
        let menu = model.fileMenuIdentity, review = model.reviewIdentity
        let lifecycle = model.client.backendLifecycleID
        let current = {
            menu == model.fileMenuIdentity && review == model.reviewIdentity
                && lifecycle == model.client.backendLifecycleID
                && !model.busy && !model.confirmingRead && !model.confirmingClose && !showingRecovery
        }
        return TrainerSaveEditorDocumentBar(
            sourceLabel: text("host.saveEditor.readSourcePicker"),
            sourcePlaceholder: text("host.saveEditor.chooseSource"),
            sourceSelection: Binding(
                get: { model.selectedSourceID },
                set: { if current(), !$0.isEmpty { model.selectedSourceID = $0 } }
            ),
            sources: sourceOptions,
            sourceEnabled: !model.busy,
            sourceRefreshTitle: text("host.saveEditor.refreshFiles"),
            onRefreshSources: { if current() { model.refreshInventory() } },
            targetLabel: text("host.saveEditor.target"),
            targetPlaceholder: text("host.saveEditor.chooseTarget"),
            targetSelection: Binding(
                get: { model.selectedTargetID },
                set: { if current() { model.selectTarget($0, baseline: model.baselineGeneration) } }
            ),
            targets: targetOptions,
            targetEnabled: model.canSelectTarget
        )
        .id(menu)
    }

    @ViewBuilder
    private var documentContext: some View {
        if let source = model.source {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(text(source.kind == "managedBackup"
                        ? "host.saveEditor.backupSource"
                        : "host.saveEditor.currentSource"))
                        .font(.caption.weight(.semibold))
                    Text((source.snapshotId.map { $0 + " · " } ?? "") + source.id)
                        .font(.caption)
                        .textSelection(.enabled)
                    Spacer()
                }
                Text("SHA-256 · " + model.sourceSHA256)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            .padding(.horizontal, theme.rowHorizontalPadding)
            .padding(.bottom, theme.inlineRowVerticalPadding)
        } else if model.sources.isEmpty && !model.busy {
            TrainerEmptyState(text: text("host.saveEditor.noSources"))
        }
    }

    private func refreshRows() {
        model.query(offset: model.offset)
        if !model.hasCurrentReview { model.refreshReview() }
    }

    private var workbenchBar: some View {
        TrainerSaveEditorWorkbenchBar(
            search: $model.search,
            searchPlaceholder: text("host.saveEditor.search"),
            clearLabel: text("host.search.clear"),
            searchEnabled: model.workspaceID != nil && !model.hasWorkspaceLock,
            loading: model.queryLoading,
            onSubmit: { model.query() }
        ) {
            domainPicker
        } trailing: {
            Button(action: refreshRows) {
                TrainerGlyph(.refresh)
            }
            .buttonStyle(.borderless)
            .disabled(model.workspaceID == nil || model.hasWorkspaceLock)
            .help(text("host.saveEditor.refreshRows"))
            .accessibilityIdentifier(text("host.saveEditor.refreshRows"))
        }
    }

    private var domainPicker: some View {
        Picker(
            text("host.saveEditor.domain"),
            selection: Binding(
                get: { model.selectedDomainID ?? model.domains.first?.id ?? "" },
                set: { model.selectDomain($0) }
            )
        ) {
            ForEach(model.domains) { domain in
                Text(domain.title).tag(domain.id)
            }
        }
        .labelsHidden()
        .trainerPicker(
            .rowValue,
            state: model.workspaceID == nil || model.hasWorkspaceLock || model.domains.isEmpty ? .unavailable : .interactive
        )
    }

    private var breadcrumbBar: some View {
        ScrollView(.horizontal) {
            HStack(spacing: theme.compactControlSpacing) {
                ForEach(model.breadcrumbs.indices, id: \.self) { index in
                    let crumb = model.breadcrumbs[index]
                    let workspace = model.workspaceID, baseline = model.baselineGeneration
                    if index > 0 { Text("›").foregroundStyle(.secondary) }
                    if index == model.breadcrumbs.count - 1 {
                        Text(crumb.title).font(.caption.weight(.semibold))
                    } else {
                        Button(crumb.title) { model.browse(crumb, workspace: workspace, baseline: baseline) }
                            .buttonStyle(.borderless)
                            .font(.caption)
                            .disabled(!model.canBrowse)
                    }
                }
            }
            .padding(.horizontal, theme.rowHorizontalPadding)
            .padding(.vertical, theme.compactControlSpacing)
        }
    }

    private var retiredDrafts: some View {
        VStack(alignment: .leading, spacing: theme.compactControlSpacing) {
            TrainerDisclosureButton(isExpanded: $retiredDraftsExpanded,
                                    expandTitle: text("host.saveEditor.retiredDrafts"),
                                    collapseTitle: text("host.saveEditor.retiredDrafts"))
            TrainerDisclosure(isExpanded: retiredDraftsExpanded) {
                ScrollView {
                    VStack(alignment: .leading, spacing: theme.compactControlSpacing) {
                        ForEach(model.retiredDrafts) { draft in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(draft.name).font(.caption.weight(.semibold))
                                Text(draft.text).font(.caption.monospaced()).textSelection(.enabled)
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 120)
            }
        }.padding(theme.controlPadding)
    }

    // Preserve first appearance and the Worker's exact IDs. Coalesced pages
    // may contain many owners and more than the requested number of rows.
    private var owners: [TrainerSaveEditorOwner] {
        var groups: [TrainerSaveEditorOwner] = []
        var indices: [Data: Int] = [:]
        let pending = Dictionary(
            model.review.actions.map { ($0.byteID, $0) }, uniquingKeysWith: { first, _ in first }
        )
        for row in model.rows {
            let id = Data(row.ownerId.utf8)
            let index = indices[id] ?? groups.count
            if index == groups.count {
                indices[id] = index
                groups.append(TrainerSaveEditorOwner(id: id))
            }
            let previousGroup = groups[index].fields.last?.row.groupId
            groups[index].fields.append(TrainerSaveEditorField(
                model: model, row: row, pending: pending[row.byteID], previousGroup: previousGroup
            ))
        }
        return groups
    }

    private enum ResultsAnchor { case top }

    private func resultsScroll<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        let rows = content()
        return ScrollViewReader { proxy in
            ScrollView {
                rows.id(ResultsAnchor.top)
            }
            .onChange(of: model.resultLocation) { _, _ in
                proxy.scrollTo(ResultsAnchor.top, anchor: .top)
            }
        }
    }

    @ViewBuilder private var results: some View {
        if model.workspaceID != nil, model.failures["query"] != nil, model.rows.isEmpty {
            TrainerSecondaryActionButton(
                title: text("host.saveEditor.refreshRows"), enabled: !model.hasWorkspaceLock,
                widthRole: .sheet, action: refreshRows
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            resultPage
        }
    }

    private var resultPage: some View {
        TrainerSaveEditorResultContainer(
            phase: resultPhase,
            sourcePrompt: text("host.saveEditor.chooseSource"),
            emptyPrompt: text("host.saveEditor.empty")
        ) {
            let domainTitle = model.selectedDomain?.title ?? text("host.saveEditor.domain")
            let domainIcon = model.selectedDomain.flatMap { domainIcons[$0.id] } ?? TrainerSemanticIcon.Section.inventory
            resultsScroll {
                LazyVStack(alignment: .leading, spacing: theme.pageSpacing) {
                    TrainerSection(title: domainTitle, icon: domainIcon) {
                        ForEach(owners) { group in
                            TrainerSaveEditorOwnerRows(model: model, group: group)
                        }
                    }
                }
                .padding(.horizontal, theme.rowHorizontalPadding)
                .padding(.vertical, theme.sectionSpacing)
            }
        }
    }

    private var paging: some View {
        let summary = model.rows.isEmpty ? "0 / \(model.total)"
            : "\(model.offset + 1)–\(model.offset + model.rows.count) / \(model.total)"
        return TrainerSaveEditorPagingBar(
            summary: summary,
            previousTitle: text("host.saveEditor.previous"),
            nextTitle: text("host.saveEditor.next"),
            canPrevious: model.canPreviousPage,
            canNext: model.canNextPage,
            onPrevious: model.previousPage,
            onNext: model.nextPage
        )
    }

    private var changes: some View {
        let baseline = model.review.baselineGeneration
        let identity = model.reviewIdentity
        let accepts = {
            !showingRecovery && model.editingRow == nil && model.reviewMatchesSelection
                && model.hasCurrentReview && model.language == localization.language && identity == model.reviewIdentity
        }
        return VStack(alignment: .leading, spacing: theme.controlPadding) {
            TrainerSaveEditorReviewHeader(
                title: text("host.saveEditor.review") + " (\(model.review.count))",
                discardTitle: text("host.saveEditor.discardPrompt.discard"),
                discardEnabled: accepts() && !model.busy && model.canEditRows,
                applyTitle: text("host.saveEditor.applyChanges"),
                applyEnabled: accepts() && model.canApply,
                onDiscard: {
                    guard accepts() else { return }
                    model.cancel(baseline: baseline)
                },
                onApply: {
                    guard accepts() else { return }
                    model.apply(baseline: baseline)
                }
            )
            .id(identity)
            if let error = model.review.validationError {
                TrainerInlineNotice(color: theme.warning) {
                    Text(localization.string(error.presentation, arguments: error.arguments))
                        .font(.caption)
                        .foregroundStyle(theme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: theme.compactControlSpacing) {
                    ForEach(model.review.actions, id: \.byteID) { action in
                        TrainerListCard {
                            VStack(alignment: .leading, spacing: theme.compactControlSpacing / 2) {
                                HStack(alignment: .firstTextBaseline, spacing: theme.compactControlSpacing) {
                                    Text(action.name).font(.subheadline.weight(.semibold))
                                    Spacer()
                                    Button {
                                        guard accepts() else { return }
                                        model.unstage(action.id, baseline: baseline)
                                    } label: {
                                        TrainerGlyph(.trash)
                                    }
                                    .buttonStyle(.borderless)
                                    .id(identity)
                                    .help(text("host.saveEditor.remove"))
                                    .accessibilityIdentifier("saveEditor.remove." + action.id)
                                    .disabled(!accepts() || !model.canEditEntry(action.id, baseline: baseline))
                                }
                                Text(action.before + " → " + action.after)
                                    .font(.caption.monospacedDigit())
                                    .textSelection(.enabled)
                                ForEach(action.effects, id: \.byteID) { effect in
                                    Text(effect.name + ": " + effect.before + " → " + effect.after)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, theme.rowHorizontalPadding)
        .padding(.vertical, theme.inlineRowVerticalPadding)
        .trainerSurface(.panel)
    }

    private func applied(_ receipt: TrainerSaveEditorReceipt) -> some View {
        TrainerSaveEditorReceiptPanel(
            title: text("host.saveEditor.applied"),
            maintenanceWarning: receipt.maintenanceWarning,
            namingWarning: receipt.namingWarning
        ) {
            ForEach(receipt.displayChanges ?? []) { change in
                Text(change.name + ": " + change.displayValue)
                    .font(.caption.monospacedDigit())
                    .textSelection(.enabled)
            }
            Text(receipt.target.id).font(.caption).textSelection(.enabled)
            Text("SHA-256 · " + receipt.installedSHA256)
                .font(.caption2.monospaced())
                .textSelection(.enabled)
            if let backup = receipt.previousSnapshotId {
                let title = text("host.saveEditor.recoverableBackup") + ": " + backup
                if let management = toolWindows.saveManagement {
                    Button(title) { management.open(backup) }
                        .buttonStyle(.link)
                        .disabled(model.busy || !management.canOpen())
                        .accessibilityIdentifier("trainer.save.revealBackup")
                } else {
                    Text(title).font(.caption).textSelection(.enabled)
                }
            }
            Text(text(receipt.runtimeReloaded == true ? "host.saveEditor.runtimeReloaded" :
                      receipt.hot == true ? "host.saveEditor.hot" : "host.saveEditor.loadInGame"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct TrainerSaveEditorOwner: Identifiable, Equatable {
    let id: Data
    var fields: [TrainerSaveEditorField] = []
}

private struct TrainerSaveEditorOwnerRows: View {
    let model: TrainerSaveEditorModel
    let group: TrainerSaveEditorOwner
    @Environment(\.trainerTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let owner = group.fields.first?.row.owner, !owner.isEmpty {
                Text(owner)
                    .font(.headline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, theme.rowHorizontalPadding)
                    .padding(.vertical, theme.sectionSpacing)
                    .trainerSurface(.subtle)
            }
            ForEach(group.fields) { field in
                if field.showsHeading {
                    Text(field.row.group)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, theme.rowHorizontalPadding)
                        .padding(.top, theme.sectionSpacing)
                }
                if field.showsDivider {
                    Divider().padding(.horizontal, theme.rowHorizontalPadding)
                }
                TrainerSaveEditorFieldRow(model: model, field: field)
            }
        }
        .trainerSurface(.panel, cornerRadius: theme.panelCornerRadius)
        .trainerGroupedRows()
    }
}

// Only the parent observes the editor. Include the exact draft and document
// identity even when a native field has the same formatted scalar on screen.
// Bindings still consult the live model and validate their original workspace.
private struct TrainerSaveEditorField: Identifiable, Equatable {
    let id: Data
    let row: TrainerSaveEditorRow
    let workspace: String?
    let pending: TrainerSaveEditorReview.Action?
    let editable: Bool
    let canBrowse: Bool
    let showsDivider: Bool
    let showsHeading: Bool
    private let document: UUID
    private let draft: Data?

    @MainActor
    init(
        model: TrainerSaveEditorModel, row: TrainerSaveEditorRow,
        pending: TrainerSaveEditorReview.Action?, previousGroup: String?
    ) {
        id = row.byteID
        self.row = row
        self.pending = pending
        workspace = model.workspaceID
        document = model.fileMenuIdentity.document
        editable = model.canEdit(row)
        canBrowse = (row.navigation != nil || (row.hasDetail == true && !row.editable)) && model.canBrowse
        draft = model.textDraft(row).map { Data($0.utf8) }
        showsDivider = previousGroup != nil
        showsHeading = !row.group.isEmpty && previousGroup?.utf8.elementsEqual(row.groupId.utf8) != true
    }
}

private struct TrainerSaveEditorFieldRow: View {
    let model: TrainerSaveEditorModel
    let field: TrainerSaveEditorField
    private var row: TrainerSaveEditorRow { field.row }
    private var workspace: String? { field.workspace }
    private var pending: TrainerSaveEditorReview.Action? { field.pending }
    private var editable: Bool { field.editable }

    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    private func scalarTextOrEmptyIfUnset(_ value: TrainerSaveEditorJSONValue?) -> String? {
        if let value {
            if value == .null { return "" }
            return row.editorText(value)
        }
        return ""
    }

    private func isUnsetOrBool(_ value: TrainerSaveEditorJSONValue?) -> Bool {
        guard let value else { return true }
        switch value.wire {
        case .null, .bool:
            return true
        default:
            return false
        }
    }

    private func text(_ key: String) -> String { localization.localized(key) }
    private func value(for pending: TrainerSaveEditorReview.Action?) -> TrainerSaveEditorJSONValue? {
        if let pending {
            return pending.operation == "unset" ? nil : pending.value
        }
        return row.value
    }
    private var effectiveValue: TrainerSaveEditorJSONValue? { value(for: pending) }
    private var displayValue: String { pending?.after ?? row.displayValue }

    // AppKit can retain the original binding while a review changes.
    private var currentValue: TrainerSaveEditorJSONValue? {
        value(for: model.review.actions.first { $0.id.utf8.elementsEqual(row.id.utf8) })
    }

    private func openDetail() {
        guard model.isCurrentRow(row, workspace: workspace) else { return }
        model.detail(row.id, baseline: row.baselineGeneration)
    }

    var body: some View {
        let warningHelp = row.warning.flatMap { $0.isEmpty ? nil : $0 } ?? ""
        VStack(alignment: .leading, spacing: 4) {
            TrainerLabeledControlRow(
                title: row.name,
                icon: .edit,
                tint: theme.accent,
                emphasized: pending != nil,
                helpText: warningHelp
            ) {
                controls.disabled(!editable)
                if row.navigation != nil {
                    TrainerSecondaryActionButton(title: text("host.saveEditor.browse"), enabled: field.canBrowse, widthRole: .sheet) {
                        model.browse(row, workspace: workspace)
                    }
                }
                if row.hasDetail == true && !row.editable {
                    TrainerSecondaryActionButton(title: text("host.saveEditor.detail"), enabled: field.canBrowse,
                                                 widthRole: .sheet, action: openDetail)
                }
                if editable && row.operations.contains("unset") {
                    TrainerOverflowMenu(enabled: editable) {
                        Button(text("host.saveEditor.unset"), role: .destructive) {
                            model.stage(row, operation: "unset", workspace: workspace)
                        }
                    }
                }
            }

            if let content = row.content {
                ForEach(content.indices, id: \.self) { index in
                    let line = content[index]
                    Text(line.speaker.isEmpty ? line.text : line.speaker + ": " + line.text)
                        .font(.caption).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, theme.rowHorizontalPadding)
                }
            }
            if !row.typedText, case .some(.string(let content)) = effectiveValue?.wire,
               content.count > 80 || content.contains("\n") {
                Text(content)
                    .font(.caption)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, theme.rowHorizontalPadding)
            }
            if let warning = row.warning, !warning.isEmpty {
                Text(warning)
                    .font(.caption)
                    .foregroundStyle(theme.warning)
                    .padding(.horizontal, theme.rowHorizontalPadding)
                    .padding(.bottom, theme.compactControlSpacing)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var controls: some View {
        let warningHelp = row.warning.flatMap { $0.isEmpty ? nil : $0 }
        if !row.editable {
            Text(displayValue)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .help(warningHelp ?? "")
        } else if let action = row.rowAction {
            TrainerSecondaryActionButton(title: action.title, enabled: editable && row.operations.contains(action.operation),
                                         widthRole: .sheet, helpText: warningHelp) {
                model.performRowAction(row, workspace: workspace)
            }
        } else if row.choices.contains(where: { $0.descriptions?[localization.language.rawValue] != nil }) {
            TrainerNestedPopupButton(
                title: .init(primary: displayValue),
                entries: row.choices.enumerated().map { index, choice in
                    .item(id: String(index), label: .init(primary: choice.name), enabled: editable,
                          selected: choice.value == effectiveValue, toolTip: choice.descriptions?[localization.language.rawValue])
                }, menuTitle: row.name, toolTip: warningHelp
            ) { value in
                guard let index = Int(value), row.choices.indices.contains(index) else { return }
                model.stage(row, operation: "set", value: row.choices[index].value.anyObject, workspace: workspace)
            }
            .trainerPicker(.rowValue, state: editable ? .interactive : .unavailable)
        } else if !row.choices.isEmpty {
            Picker(
                row.name,
                selection: Binding(
                    get: {
                        let selected = currentValue
                        return row.choices.firstIndex(where: { $0.value == selected }) ?? -1
                    },
                    set: { index in
                        guard row.choices.indices.contains(index) else { return }
                        model.stage(row, operation: "set", value: row.choices[index].value.anyObject, workspace: workspace)
                    }
                )
            ) {
                Text(displayValue).tag(-1)
                ForEach(row.choices.indices, id: \.self) { index in
                    Text(row.choices[index].name).tag(index)
                }
            }
            .labelsHidden()
            .trainerPicker(.rowValue, state: editable ? .interactive : .unavailable)
            .help(warningHelp ?? "")
        } else if row.valueType == "boolean", isUnsetOrBool(effectiveValue) {
            let enabled: Bool = if case .some(.bool(let value)) = effectiveValue?.wire { value } else { false }
            TrainerToggleControl(
                title: row.name,
                isOn: enabled,
                enabled: editable,
                helpText: warningHelp ?? row.name
            ) { newValue in
                model.stage(row, operation: "set", value: newValue, workspace: workspace)
            }
        } else if (row.valueType == "integer" || row.valueType == "number" || row.valueType == "string"),
                  let scalar = scalarTextOrEmptyIfUnset(effectiveValue) {
            TrainerTextField(
                title: row.name,
                text: Binding(get: { model.textDraft(row) ?? scalar }, set: { text in
                    guard let current = model.currentScalarRow(row, workspace: workspace) else { return }
                    model.updateTextDraft(text.utf8.elementsEqual(scalar.utf8) ? nil : text, row: current, workspace: workspace)
                }),
                helpText: warningHelp,
                onEditingChanged: { active in
                    model.editingChanged(row.id, baseline: row.baselineGeneration, active: active)
                },
                onCommit: { completed in
                    guard !model.confirmingClose, let current = model.currentScalarRow(row, workspace: workspace) else {
                        return completed.text
                    }
                    guard completed.changed || !completed.text.utf8.elementsEqual(scalar.utf8) else {
                        return model.textDraft(row) ?? (row.editorText(currentValue) ?? "")
                    }
                    return model.commitText(current, text: completed.text, workspace: workspace) { token in
                        completed.rejected(message: localization.string(token), restoring: completed.text)
                    }
                }
            )
            .frame(width: row.valueType == "string" ? 280 : 155)
        } else {
            Text(displayValue)
                .font(.caption)
                .lineLimit(3)
                .textSelection(.enabled)
                .frame(maxWidth: 220, alignment: .trailing)
                .help(warningHelp ?? "")
            TrainerSecondaryActionButton(
                title: text(row.typedText ? "host.saveEditor.editTypedText" : "host.saveEditor.editJson"),
                enabled: editable,
                widthRole: .sheet,
                helpText: warningHelp,
                action: openDetail
            )
        }
    }
}

package struct TrainerSaveJSONEditorView: NSViewRepresentable {
    let title: String
    @Binding var text: String
    @Binding var focused: Bool
    var helpText: String? = nil
    var onCancel: (() -> Void)? = nil
    @Environment(\.isEnabled) private var enabled

    package init(
        title: String,
        text: Binding<String>,
        focused: Binding<Bool>,
        helpText: String? = nil,
        onCancel: (() -> Void)? = nil
    ) {
        self.title = title
        self._text = text
        self._focused = focused
        self.helpText = helpText
        self.onCancel = onCancel
    }

    final class ScrollView: NSScrollView {
        override func tile() {
            super.tile()
            guard let view = documentView as? NSTextView else { return }
            let minimum = NSSize(width: 0, height: contentSize.height)
            if view.minSize != minimum { view.minSize = minimum }
            let size = NSSize(width: contentSize.width, height: max(view.frame.height, contentSize.height))
            if view.frame.size != size { view.setFrameSize(size) }
        }
    }

    final class TextView: NSTextView {
        var focusChanged: ((Bool) -> Void)?
        var onCancel: (() -> Void)?
        override func becomeFirstResponder() -> Bool {
            guard isEditable && isSelectable else { return false }
            let accepted = super.becomeFirstResponder()
            if accepted { focusChanged?(true) }
            return accepted
        }
        override func resignFirstResponder() -> Bool {
            let accepted = super.resignFirstResponder()
            if accepted { focusChanged?(false) }
            return accepted
        }
        override func cancelOperation(_ sender: Any?) {
            if !hasMarkedText(), let onCancel {
                onCancel()
                return
            }
            super.cancelOperation(sender)
        }
    }

    package final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: TrainerSaveJSONEditorView
        init(_ parent: TrainerSaveJSONEditorView) { self.parent = parent }
        func focusChanged(_ focused: Bool) {
            if parent.focused != focused { parent.focused = focused }
        }
        package func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            parent.text = view.string
        }
        package func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.cancelOperation(_:)),
               !textView.hasMarkedText(),
               let cancel = parent.onCancel {
                cancel()
                return true
            }
            return false
        }
    }

    package func makeCoordinator() -> Coordinator { Coordinator(self) }

    package func makeNSView(context: Context) -> NSScrollView {
        let scroll = ScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        let view = TextView(frame: scroll.contentView.bounds)
        view.delegate = context.coordinator
        view.focusChanged = { [weak coordinator = context.coordinator] in coordinator?.focusChanged($0) }
        view.onCancel = onCancel
        view.isRichText = false
        view.importsGraphics = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.allowsUndo = true
        view.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.containerSize = NSSize(width: scroll.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = true
        view.textContainerInset = NSSize(width: 6, height: 6)
        view.string = text
        view.isEditable = enabled
        view.isSelectable = enabled
        view.identifier = NSUserInterfaceItemIdentifier(title)
        view.setAccessibilityIdentifier(title)
        if scroll.toolTip != helpText { scroll.toolTip = helpText }

        if view.toolTip != helpText { view.toolTip = helpText }

        scroll.documentView = view
        return scroll
    }

    package func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        let view = scroll.documentView as! TextView
        view.onCancel = onCancel
        if view.string != text { view.string = text }
        view.isEditable = enabled
        view.isSelectable = enabled
        view.identifier = NSUserInterfaceItemIdentifier(title)
        view.setAccessibilityIdentifier(title)
        if scroll.toolTip != helpText { scroll.toolTip = helpText }

        if view.toolTip != helpText { view.toolTip = helpText }

        if !enabled || !focused, view.window?.firstResponder === view {
            view.window?.makeFirstResponder(nil)
        }
    }

    package static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        let view = scroll.documentView as! TextView
        view.focusChanged = nil
        view.onCancel = nil
        view.delegate = nil
    }
}

/// The Worker owns what constitutes evidence; Core renders no domain or
/// condition semantics, just the returned selectable localized document.
private struct TrainerSaveEvidenceSheet: View {
    let row: TrainerSaveEditorRow
    let dismiss: () -> Void
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme

    var body: some View {
        TrainerSheetScaffold(title: row.name, icon: .edit, width: 700) {
            Text(row.owner + " · " + row.group).font(.caption).foregroundStyle(.secondary)
        } content: {
            ScrollView {
                VStack(alignment: .leading, spacing: theme.compactControlSpacing) {
                    Text(row.displayValue).font(.subheadline.weight(.semibold)).textSelection(.enabled)
                    if let warning = row.warning, !warning.isEmpty {
                        Text(warning).font(.caption).foregroundStyle(theme.warning).textSelection(.enabled)
                    }
                    if let content = row.content {
                        ForEach(content.indices, id: \.self) { index in
                            let line = content[index]
                            VStack(alignment: .leading, spacing: 2) {
                                if !line.speaker.isEmpty { Text(line.speaker).font(.caption.weight(.semibold)) }
                                Text(line.text).font(.caption).textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(minHeight: 180, maxHeight: 450)
        } footer: {
            HStack {
                Spacer()
                TrainerPrimaryActionButton(title: localization.localized("host.done"), enabled: true, widthRole: .sheet, action: dismiss)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }
}

private struct TrainerSaveJSONSheet: View {
    @ObservedObject var model: TrainerSaveEditorModel
    let row: TrainerSaveEditorRow
    let workspace: String?
    let detailID: UUID

    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var json = ""
    @State private var initial = ""
    @State private var appendKey = "null"
    @State private var initialKey = "null"
    @State private var appending = false
    @State private var initialAppending = false
    @State private var editingKey = false
    @State private var staging = false
    @State private var closeAfterStage = false
    @State private var discarding = false
    @State private var editing = false

    private func text(_ key: String) -> String { localization.localized(key) }
    private var action: TrainerSaveEditorReview.Action? { model.review.actions.first { $0.id.utf8.elementsEqual(row.id.utf8) } }
    private var ownsDetail: Bool { !discarding && detailID == model.detailID }
    private var draftChanged: Bool {
        !json.utf8.elementsEqual(initial.utf8) || appending != initialAppending ||
            (appending && !appendKey.utf8.elementsEqual(initialKey.utf8))
    }
    private func retainDraft() {
        guard ownsDetail else { return }
        model.updateSheetDraft(draftChanged, detailID: detailID)
    }
    private func draftBinding(_ binding: Binding<String>) -> Binding<String> {
        Binding(get: { binding.wrappedValue }, set: { value in
            guard ownsDetail, !model.confirmingClose else { return }
            binding.wrappedValue = value
            retainDraft()
        })
    }

    var body: some View {
        TrainerSheetScaffold(title: row.name, icon: .edit, width: 700) {
            if !row.owner.isEmpty {
                Text(row.owner + " · " + row.group)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } content: {
            let editorHelp = text(row.typedText ? "host.saveEditor.typedTextHelp" : "host.saveEditor.jsonHelp")
            VStack(alignment: .leading, spacing: theme.sectionSpacing) {
                if let warning = row.warning, !warning.isEmpty {
                    Text(warning)
                        .font(.caption)
                        .foregroundStyle(theme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if row.operations.contains("append") && row.operations.contains("set") {
                    TrainerToggleControl(title: text("host.saveEditor.append"), isOn: appending,
                                         enabled: !staging && model.canEdit(row), helpText: text("host.saveEditor.append")) { enabled in
                        appending = enabled
                        json = enabled ? (row.appendDefaults?.value ?? .null).jsonText : row.sheetText(action?.operation == "set" ? action?.value : nil)
                        retainDraft()
                    }
                }
                if appending {
                    Text(text("host.saveEditor.appendKey")).font(.caption.weight(.semibold))
                    TrainerSaveJSONEditorView(title: text("host.saveEditor.appendKey"), text: draftBinding($appendKey),
                                              focused: $editingKey, helpText: editorHelp, onCancel: finishSheet)
                        .frame(minHeight: 90, maxHeight: 130)
                        .disabled(staging)
                    Text(text("host.saveEditor.appendValue")).font(.caption.weight(.semibold))
                }
                TrainerSaveJSONEditorView(
                    title: row.name,
                    text: draftBinding($json),
                    focused: $editing,
                    helpText: editorHelp,
                    onCancel: finishSheet
                )
                .frame(minHeight: 280)
                .overlay(RoundedRectangle(cornerRadius: theme.compactCornerRadius).stroke(theme.accent.opacity(0.35)))
                .disabled(staging)
                .help(editorHelp)
                .onChange(of: editing) { old, current in
                    guard ownsDetail else { return }
                    if old && !current && !discarding && !model.confirmingClose && !row.operations.contains("append") { commit() }
                    model.editingChanged(row.id, baseline: row.baselineGeneration, active: current)
                }
                // The Worker's own reason, or Core's if the text is not JSON.
                if let failure = model.failures[.entry(row.byteID)] {
                    TrainerInlineNotice(color: theme.warning) {
                        Text(localization.string(failure))
                            .font(.caption)
                            .foregroundStyle(theme.warning)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .disabled(!model.canEdit(row))
        } footer: {
            HStack(spacing: theme.compactControlSpacing) {
                TrainerSecondaryActionButton(
                    title: text("host.cancel"),
                    enabled: !model.busy && !staging,
                    widthRole: .sheet,
                    action: cancelSheet
                )
                if action != nil {
                    TrainerSecondaryActionButton(
                        title: text("host.saveEditor.remove"),
                        enabled: !model.busy && !staging && model.canEdit(row),
                        widthRole: .sheet
                    ) {
                        guard ownsDetail, !model.busy else { return }
                        discarding = true
                        editing = false
                        staging = true
                        model.unstage(row.id, baseline: row.baselineGeneration) { accepted in
                            staging = false
                            guard model.detailID == detailID else { return }
                            if accepted { model.discardDraft(row, workspace: workspace) } else { discarding = false }
                        }
                    }
                }
                Spacer()
                TrainerPrimaryActionButton(
                    title: text("host.done"),
                    enabled: !model.busy && !staging && model.canEdit(row),
                    widthRole: .sheet
                ) {
                    finishSheet()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .trainerDismissTextEditingOnClickAway()
        .interactiveDismissDisabled(model.busy || staging)
        .trainerSheetDoneGestures(
            enabled: !model.busy && !staging && model.canEdit(row),
            perform: finishSheet
        )
        .onDisappear {
            editing = false
            if model.detailID == detailID { model.editingChanged(row.id, baseline: row.baselineGeneration, active: false) }
        }
        .onAppear {
            appending = action?.operation == "append" || (!row.operations.contains("set") && row.operations.contains("append"))
            if appending, let pair = action?.value?.object {
                appendKey = (pair["key"] ?? .null).jsonText
                json = (pair["value"] ?? .null).jsonText
            } else {
                appendKey = (row.appendDefaults?.key ?? .null).jsonText
                json = appending ? (row.appendDefaults?.value ?? .null).jsonText : row.sheetText(action?.value)
            }
            initial = json
            initialKey = appendKey
            initialAppending = appending
        }
    }

    private func finishSheet() {
        guard ownsDetail, !model.busy && !staging && model.canEdit(row) else { return }
        commit(closeWhenAccepted: true)
        editing = false
    }

    private func cancelSheet() {
        guard ownsDetail, !model.busy && !staging else { return }
        discarding = true
        editing = false
        model.discardDraft(row, workspace: workspace)
    }

    private func commit(closeWhenAccepted: Bool = false) {
        if closeWhenAccepted { closeAfterStage = true }
        guard ownsDetail, !staging else { return }
        guard draftChanged else {
            if closeAfterStage { model.discardDraft(row, workspace: workspace) }
            return
        }
        let submittedJSON = json, submittedKey = appendKey, submittedAppend = appending
        staging = true
        let enqueued = model.commitSheet(row, text: submittedJSON, appendKey: submittedAppend ? submittedKey : nil, workspace: workspace) { accepted in
            staging = false
            guard ownsDetail else { return }
            guard accepted else {
                closeAfterStage = false
                return
            }
            initial = submittedJSON
            initialKey = submittedKey
            initialAppending = submittedAppend
            retainDraft()
            if closeAfterStage && json.utf8.elementsEqual(submittedJSON.utf8) && appendKey.utf8.elementsEqual(submittedKey.utf8) && appending == submittedAppend {
                discarding = true
                editing = false
                model.editingChanged(row.id, baseline: row.baselineGeneration, active: false)
                model.dismissDetail()
            }
            closeAfterStage = false
        }
        if !enqueued {
            staging = false
            closeAfterStage = false
        }
    }
}
