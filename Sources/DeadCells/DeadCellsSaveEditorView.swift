import SwiftUI
import TrainerCore

struct DeadCellsSaveEditorView: View {
    @StateObject private var model: DeadCellsSaveEditorModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @Environment(\.trainerCloseToolWindow) private var closeWindow
    @State private var search = ""
    @State private var category = ""
    @State private var page = 0
    @State private var requestedSource: DeadCellsSaveSource?
    @State private var confirmRead = false
    @State private var confirmApply = false
    @State private var edit: DeadCellsSaveEditorModel.FieldEdit?

    private let pageSize = 40

    init(model: DeadCellsSaveEditorModel) { _model = StateObject(wrappedValue: model) }

    private func text(_ key: String, _ arguments: [String] = []) -> String {
        localization.string(key, arguments: arguments)
    }

    private var rows: [DeadCellsField] { model.workspace?.rows ?? [] }
    private var categories: [String] { Array(Set(rows.map(\.category))).sorted() }
    private var filtered: [DeadCellsField] {
        rows.filter { (category.isEmpty || $0.category == category) && $0.matches(search, using: localization, catalog: model.catalog) }
    }
    private var staged: [DeadCellsField] { rows.filter { $0.staged == true } }
    private var phase: TrainerSaveEditorResultPhase {
        if model.workspace == nil { return model.busy ? .loading : .source }
        return filtered.isEmpty ? .empty : .content
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            documents
            messages
            Divider()
            searchBar
            Divider()
            TrainerSaveEditorWorkspace(identity: model.workspace.map { AnyHashable($0.workspaceId) },
                                       hasReview: !staged.isEmpty, busy: model.busy, showsPaging: filtered.count > pageSize) {
                results
            } paging: {
                paging
            } review: {
                review
            }
            if let receipt = model.workspace?.receipt {
                Divider()
                TrainerSaveEditorReceiptPanel(title: text("host.saveEditor.applied"), maintenanceWarning: nil, namingWarning: nil) {
                    VStack(alignment: .leading, spacing: theme.compactControlSpacing) {
                        Text(receipt.relativePath).textSelection(.enabled)
                        Text(text("host.saveEditor.loadInGame")).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .trainerSaveEditorWindow()
        .onAppear(perform: model.refreshInventory)
        .onChange(of: search) { page = 0 }
        .onChange(of: category) { page = 0 }
        .onChange(of: model.workspace?.workspaceId) {
            page = 0
            if !categories.contains(category) { category = "" }
        }
        .confirmationDialog(text("deadcells.save.readConfirm"), isPresented: $confirmRead) {
            Button(text("host.saveEditor.read"), role: .destructive) {
                if let requestedSource, let source = model.sources.first(where: { $0.id == requestedSource.id }) {
                    model.open(source)
                }
                requestedSource = nil
            }
            Button(text("host.cancel"), role: .cancel) { requestedSource = nil }
        } message: {
            Text(text("deadcells.save.readConfirmDetail"))
        }
        .confirmationDialog(text("deadcells.save.confirm"), isPresented: $confirmApply) {
            Button(text("deadcells.save.apply"), action: model.apply)
        } message: {
            Text(text("deadcells.save.applyMessage", [model.workspace?.target?.relativePath ?? ""]))
        }
        .sheet(item: $edit) { selection in
            DeadCellsSaveFieldEditor(model: model, edit: selection) {
                if edit?.id == selection.id { edit = nil }
            }
        }
    }

    private var header: some View {
        TrainerSaveEditorWindowHeader(
            title: text("deadcells.save.title"),
            subtitle: model.snapshotID ?? model.source?.relativePath,
            busy: model.busy, refreshTitle: text("deadcells.save.reread"),
            refreshEnabled: model.currentListedSource != nil && !model.busy && model.backendReady,
            doneTitle: text("host.done"), doneEnabled: !model.busy,
            onRefresh: { if let source = model.currentListedSource { requestRead(source) } },
            onDone: { closeWindow?() }
        )
    }

    private var documents: some View {
        let sources = model.sources.map { TrainerSaveEditorDocumentOption(id: $0.id, title: $0.title(using: localization)) }
        let targetFiles = model.snapshotID == nil ? model.source.map { [$0] } ?? [] : model.matchingTargets
        let targets = targetFiles.map { TrainerSaveEditorDocumentOption(id: $0.id, title: $0.title(using: localization)) }
        return TrainerSaveEditorDocumentBar(
            sourceLabel: text("host.saveEditor.source"), sourcePlaceholder: text("deadcells.save.select"),
            sourceSelection: Binding(get: { model.source?.id ?? "" }, set: { id in
                guard let source = model.sources.first(where: { $0.id == id }), source != model.source else { return }
                requestRead(source)
            }),
            sources: sources, sourceEnabled: model.backendReady && !model.busy,
            sourceRefreshTitle: text("deadcells.save.refresh"), onRefreshSources: model.refreshInventory,
            targetLabel: text("host.saveEditor.target"), targetPlaceholder: text("deadcells.save.selectTarget"),
            targetSelection: Binding(get: { model.workspace?.target?.id ?? "" }, set: model.selectTarget),
            targets: targets, targetEnabled: model.snapshotID != nil && model.canEdit && !targets.isEmpty
        )
    }

    @ViewBuilder
    private var messages: some View {
        let warnings = (model.workspace?.warnings ?? []) + (model.gameRunning ? ["deadcells.save.quitFirst"] : [])
        TrainerSaveEditorFailureBanner(failures: [model.error].compactMap { $0 } + warnings.map { TrainerTextToken(key: $0) })
        TrainerSaveEditorRecoveryBanner(message: text("deadcells.save.recovery"), recoveryPath: model.recoveryPath)
    }

    private var searchBar: some View {
        TrainerSaveEditorWorkbenchBar(
            search: $search, searchPlaceholder: text("deadcells.save.search"), clearLabel: text("host.search.clear"),
            searchEnabled: model.workspace != nil && !model.busy, loading: false, onSubmit: { page = 0 }
        ) {
            Picker(text("deadcells.fields.category"), selection: $category) {
                Text(text("deadcells.fields.all")).tag("")
                ForEach(categories, id: \.self) { key in Text(text("deadcells.category.\(key)")).tag(key) }
            }
            .labelsHidden()
            .trainerPicker(.form, state: model.workspace == nil ? .unavailable : .interactive)
        } trailing: {
            EmptyView()
        }
    }

    private var results: some View {
        let rows = filtered
        let start = min(page, max(0, (rows.count - 1) / pageSize)) * pageSize
        return TrainerSaveEditorResultContainer(
            phase: phase, sourcePrompt: text(model.sources.isEmpty ? "deadcells.save.empty" : "deadcells.save.select"),
            emptyPrompt: text("deadcells.fields.empty")
        ) {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(rows.dropFirst(start).prefix(pageSize)) { field in
                        resultRow(field)
                        Divider()
                    }
                }
            }
        }
    }

    private func resultRow(_ field: DeadCellsField) -> some View {
        TrainerLabeledControlRow(title: field.title(using: localization, catalog: model.catalog),
                                 icon: TrainerSemanticIcon.Action.edit, tint: theme.inactive, emphasized: false) {
            Text(field.value.display(using: localization)).monospacedDigit()
            editButton(field)
        }
    }

    private func editButton(_ field: DeadCellsField) -> some View {
        TrainerSecondaryActionButton(title: text("deadcells.save.edit"), enabled: model.canEdit && field.editable != false,
                                     widthRole: .sheet) { edit = model.editField(field.id) }
            .accessibilityIdentifier("deadcells.save.edit." + field.id)
    }

    private var paging: some View {
        let total = max(1, (filtered.count + pageSize - 1) / pageSize)
        let current = min(page, total - 1)
        return TrainerSaveEditorPagingBar(
            summary: text("deadcells.fields.page", [String(current + 1), String(total)]),
            previousTitle: text("deadcells.fields.previous"), nextTitle: text("deadcells.fields.next"),
            canPrevious: current > 0, canNext: current + 1 < total,
            onPrevious: { page = current - 1 }, onNext: { page = current + 1 }
        )
    }

    private var review: some View {
        VStack(alignment: .leading, spacing: theme.compactControlSpacing) {
            TrainerSaveEditorReviewHeader(title: text("deadcells.save.staged", [String(staged.count)]),
                                          discardTitle: text("deadcells.save.discard"), discardEnabled: model.canEdit,
                                          applyTitle: text("deadcells.save.apply"), applyEnabled: model.canApply,
                                          onDiscard: model.discard, onApply: { confirmApply = true })
            ScrollView {
                LazyVStack(spacing: theme.compactControlSpacing) {
                    ForEach(staged) { field in
                        TrainerListCard {
                            HStack(spacing: theme.compactControlSpacing) {
                                Text(field.title(using: localization, catalog: model.catalog))
                                Spacer()
                                Text(field.original?.display(using: localization) ?? "—").foregroundStyle(.secondary)
                                Image(systemName: "arrow.right").accessibilityHidden(true)
                                Text(field.value.display(using: localization)).monospacedDigit()
                                editButton(field)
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

    private func requestRead(_ source: DeadCellsSaveSource) {
        guard !model.busy else { return }
        if staged.isEmpty { model.open(source) }
        else {
            requestedSource = source
            confirmRead = true
        }
    }
}

private struct DeadCellsSaveFieldEditor: View {
    @ObservedObject var model: DeadCellsSaveEditorModel
    let edit: DeadCellsSaveEditorModel.FieldEdit
    let close: () -> Void
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @State private var draft: String
    @State private var selected: Bool
    @State private var staging = false
    @State private var rejection: TrainerTextToken?

    init(model: DeadCellsSaveEditorModel, edit: DeadCellsSaveEditorModel.FieldEdit, close: @escaping () -> Void) {
        self.model = model
        self.edit = edit
        self.close = close
        _draft = State(initialValue: edit.field.value.display)
        _selected = State(initialValue: edit.field.value == .boolean(true))
    }

    private var value: DeadCellsValue? {
        edit.field.kind == "boolean" ? .boolean(selected) : edit.field.parse(draft)
    }

    private var correction: TrainerTextToken? {
        if !model.owns(edit) { return .init(key: "deadcells.save.staleDraft") }
        if value == nil { return .init(key: "deadcells.fields.invalid") }
        return rejection
    }

    private var canSubmit: Bool {
        !staging && model.canEdit && model.owns(edit) && value.map { !edit.field.value.matches($0) } == true
    }

    var body: some View {
        let title = edit.field.title(using: localization, catalog: model.catalog)
        TrainerSheetScaffold(title: title, icon: TrainerSemanticIcon.Action.edit, width: 470) {
            if staging { TrainerLoadingIndicator() }
        } content: {
            if edit.field.kind == "boolean" {
                TrainerToggleControl(title: title, isOn: selected, enabled: !staging, onChange: { selected = $0 })
                    .accessibilityIdentifier("deadcells.save.field.value")
            } else {
                // Disabling a focused native field can end editing after the click. The submitted
                // draft belongs to this sheet until the worker replies, not to that blur callback.
                TrainerTextField(title: title, text: Binding(get: { draft }, set: { if !staging { draft = $0 } }),
                                 accessibilityIdentifier: "deadcells.save.field.value", focusOnAppear: true)
                    .disabled(staging)
            }
            TrainerSaveEditorFailureBanner(failures: [correction].compactMap { $0 }, topPadding: 0)
        } footer: {
            HStack {
                Spacer()
                TrainerSecondaryActionButton(title: localization.string("host.cancel"), enabled: !staging, widthRole: .sheet, action: close)
                    .keyboardShortcut(.cancelAction)
                TrainerPrimaryActionButton(title: localization.string("deadcells.save.stage"), enabled: canSubmit, widthRole: .sheet) {
                    guard canSubmit, let value else { return }
                    staging = true
                    rejection = nil
                    model.stage(value, edit: edit) { failure in
                        staging = false
                        rejection = failure
                        if failure == nil { close() }
                    }
                }
                .accessibilityIdentifier("deadcells.save.field.stage")
            }
        }
        .interactiveDismissDisabled(staging)
        .onChange(of: value) { rejection = nil }
    }
}
