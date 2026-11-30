import SwiftUI
import TrainerCore

struct DeadCellsSaveEditorView: View {
    private struct Edit: Identifiable {
        let field: DeadCellsField
        let baseline: String
        var id: String { field.id }
    }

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
    @State private var edit: Edit?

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
                TrainerSaveEditorReceiptPanel(title: text("deadcells.save.applied"), maintenanceWarning: nil, namingWarning: nil) {
                    Text(receipt.relativePath).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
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
            Button(text("deadcells.save.open"), role: .destructive) {
                if let requestedSource { model.open(requestedSource) }
                else { model.reload() }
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
            DeadCellsSaveFieldEditor(field: selection.field, catalog: model.catalog) { value in
                model.stage(value, fieldID: selection.field.id, baseline: selection.baseline)
            }
        }
    }

    private var header: some View {
        TrainerSaveEditorWindowHeader(
            title: text("deadcells.save.title"),
            subtitle: model.snapshotID ?? model.source?.relativePath,
            busy: model.busy, refreshTitle: text("deadcells.save.open"),
            refreshEnabled: model.source != nil && !model.busy && model.backendReady,
            doneTitle: text("host.done"), doneEnabled: !model.busy,
            onRefresh: { requestRead(model.source) }, onDone: { closeWindow?() }
        )
    }

    private var documents: some View {
        let sources = model.sources.map { TrainerSaveEditorDocumentOption(id: $0.id, title: $0.title(using: localization)) }
        let targetFiles = model.snapshotID == nil ? model.source.map { [$0] } ?? [] : model.matchingTargets
        let targets = targetFiles.map { TrainerSaveEditorDocumentOption(id: $0.id, title: $0.title(using: localization)) }
        return TrainerSaveEditorDocumentBar(
            sourceLabel: text("deadcells.save.source"), sourcePlaceholder: text("deadcells.save.select"),
            sourceSelection: Binding(get: { model.source?.id ?? "" }, set: { id in
                guard let source = model.sources.first(where: { $0.id == id }), source != model.source else { return }
                requestRead(source)
            }),
            sources: sources, sourceEnabled: model.backendReady && !model.busy,
            sourceRefreshTitle: text("deadcells.save.refresh"), onRefreshSources: model.refreshInventory,
            targetLabel: text("deadcells.save.target"), targetPlaceholder: text("deadcells.save.selectTarget"),
            targetSelection: Binding(get: { model.workspace?.target?.id ?? "" }, set: model.selectTarget),
            targets: targets, targetEnabled: model.snapshotID != nil && model.canEdit && !targets.isEmpty
        )
    }

    @ViewBuilder
    private var messages: some View {
        TrainerSaveEditorFailureBanner(failures: [model.error].compactMap { $0 })
        TrainerSaveEditorRecoveryBanner(message: text("deadcells.save.recovery"), recoveryPath: model.recoveryPath)
        let warnings = model.workspace?.warnings ?? []
        if !warnings.isEmpty || model.gameRunning {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(warnings, id: \.self) { key in Text(text(key)) }
                if model.gameRunning { Text(text("deadcells.save.quitFirst")) }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, theme.rowHorizontalPadding)
            .padding(.bottom, theme.inlineRowVerticalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var searchBar: some View {
        TrainerSaveEditorWorkbenchBar(
            search: $search, searchPlaceholder: text("deadcells.save.search"), clearLabel: text("host.search.clear"),
            searchEnabled: model.workspace != nil, loading: false, onSubmit: { page = 0 }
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
                .padding(.horizontal, theme.rowHorizontalPadding)
            }
        }
    }

    private func resultRow(_ field: DeadCellsField) -> some View {
        HStack(spacing: theme.sectionSpacing) {
            VStack(alignment: .leading, spacing: 3) {
                Text(field.title(using: localization, catalog: model.catalog))
                Text(text("deadcells.category.\(field.category)"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(field.value.display(using: localization)).monospacedDigit()
            TrainerSecondaryActionButton(title: text("deadcells.save.edit"), enabled: model.canEdit, widthRole: .sheet) {
                if let baseline = model.workspace?.baselineGeneration { edit = Edit(field: field, baseline: baseline) }
            }
        }
        .padding(.vertical, theme.inlineRowVerticalPadding)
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
                LazyVStack(spacing: 0) {
                    ForEach(staged) { field in
                        HStack {
                            Text(field.title(using: localization, catalog: model.catalog))
                            Spacer()
                            Text(field.original?.display(using: localization) ?? "—").foregroundStyle(.secondary)
                            Image(systemName: "arrow.right").accessibilityHidden(true)
                            Text(field.value.display(using: localization)).monospacedDigit()
                        }
                        .padding(.vertical, theme.inlineRowVerticalPadding)
                        Divider()
                    }
                }
            }
        }
        .padding(theme.controlPadding)
    }

    private func requestRead(_ source: DeadCellsSaveSource?) {
        guard !model.busy else { return }
        if staged.isEmpty, let source { model.open(source) }
        else {
            requestedSource = source
            confirmRead = true
        }
    }
}

private struct DeadCellsSaveFieldEditor: View {
    let field: DeadCellsField
    let catalog: DeadCellsWorkshopCatalog?
    let stage: (DeadCellsValue) -> Void
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.dismiss) private var dismiss
    @State private var draft: String
    @State private var selected: Bool

    init(field: DeadCellsField, catalog: DeadCellsWorkshopCatalog?, stage: @escaping (DeadCellsValue) -> Void) {
        self.field = field
        self.catalog = catalog
        self.stage = stage
        _draft = State(initialValue: field.value.display)
        _selected = State(initialValue: field.value == .boolean(true))
    }

    private var value: DeadCellsValue? {
        field.kind == "boolean" ? .boolean(selected) : field.parse(draft)
    }

    var body: some View {
        let title = field.title(using: localization, catalog: catalog)
        TrainerSheetScaffold(title: title, icon: TrainerSemanticIcon.Action.edit, width: 470) {
            EmptyView()
        } content: {
            if field.kind == "boolean" {
                TrainerToggleControl(title: title, isOn: selected, onChange: { selected = $0 })
            } else {
                TrainerTextField(title: title, text: $draft, focusOnAppear: true)
                if value == nil {
                    Text(localization.string("deadcells.fields.invalid")).font(.caption).foregroundStyle(.secondary)
                }
            }
        } footer: {
            HStack {
                Spacer()
                Button(localization.localized("host.cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                TrainerPrimaryActionButton(title: localization.string("deadcells.save.stage"),
                                           enabled: value != nil, widthRole: .sheet) {
                    guard let value else { return }
                    stage(value)
                    dismiss()
                }
            }
        }
    }
}
