import AppKit
import SwiftUI
import TrainerCore

struct HadesSaveEditorView: View {
    @StateObject private var model: HadesSaveEditorModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.trainerCloseToolWindow) private var closeWindow
    @Environment(\.dismiss) private var dismiss
    @State private var reviewing = false
    @State private var selectedOwnerID: String?
    @State private var showingRecovery = false
    @State private var retiredDraftsExpanded = false

    init(model: HadesSaveEditorModel) { _model = StateObject(wrappedValue: model) }
    private func text(_ key: String, arguments: [String] = []) -> String {
        localization.string(key, arguments: arguments)
    }
    static func windowContent(_ model: HadesSaveEditorModel) -> TrainerToolWindowContent {
        TrainerToolWindowContent(
            canClose: { !model.busy }, approveClose: model.requestClose,
            closeRevision: { model.closeRevision }, onClose: model.close
        ) {
            HadesSaveEditorView(model: model)
        }
    }

    private var hasReview: Bool { model.review.count > 0 }

    private var resultPhase: TrainerSaveEditorResultPhase {
        if model.workspaceID == nil { return model.busy || model.queryLoading ? .loading : .source }
        if model.rows.isEmpty { return model.queryLoading ? .loading : .empty }
        return .content
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            sourceBar
            recoveryAvailability
            TrainerSaveEditorFailureBanner(
                failures: model.failures.keys.sorted().compactMap { model.failures[$0] }
            )
            TrainerSaveEditorRecoveryBanner(
                message: text("hades.saveEditor.recovery"),
                recoveryPath: model.recoveryPath,
                unresolved: model.recoveryUnresolved
            )
            Divider()
            if reviewing && hasReview {
                changes
            } else {
                workbench
            }
            if !model.retiredDrafts.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: theme.compactControlSpacing) {
                    TrainerDisclosureButton(
                        isExpanded: $retiredDraftsExpanded,
                        expandTitle: text("hades.saveEditor.retiredDrafts"),
                        collapseTitle: text("hades.saveEditor.retiredDrafts")
                    )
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
                }
                .padding(theme.controlPadding)
            }
            VStack(spacing: 0) {
                if let receipt = model.receipt {
                    Divider()
                    applied(receipt).transition(.opacity)
                }
            }
            .animation(TrainerMotion.animation(.transientFeedback, reduceMotion: reduceMotion),
                       value: model.receipt?.installedSHA256)
            Divider()
            actionBar
        }
        .trainerSaveEditorWindow(protectsDrafts: true)
        .animation(TrainerMotion.animation(.transientFeedback, reduceMotion: reduceMotion),
                   value: model.failures.keys.sorted())
        .animation(TrainerMotion.animation(.transientFeedback, reduceMotion: reduceMotion),
                   value: model.recoveryPath)
        .onAppear { model.open(language: localization.language) }
        .onChange(of: localization.language) { _, value in model.setLanguage(value) }
        .onChange(of: model.search) { _, _ in model.searchChanged() }
        .onChange(of: model.review.count) { _, count in
            if count == 0 { reviewing = false }
            if count > 0 || model.receipt == nil {
                TrainerSaveEditorAccessibility.announce(text("hades.saveEditor.changes") + " (\(count))")
            }
        }
        .onChange(of: model.receipt?.installedSHA256) { _, receipt in
            if receipt != nil { TrainerSaveEditorAccessibility.announce(text("hades.saveEditor.applied")) }
        }
        .onChange(of: model.baselineGeneration) { _, _ in
            reviewing = false
            selectedOwnerID = nil
            retiredDraftsExpanded = false
        }
        .onChange(of: model.retiredDrafts.isEmpty) { _, isEmpty in
            if isEmpty { retiredDraftsExpanded = false }
        }
        .sheet(isPresented: $showingRecovery, onDismiss: {
            model.resetRepairPlan()
            if model.recovery.receipt != nil { model.refreshInventory() }
        }) {
            HadesSaveRecoveryView(model: model)
                .modifier(HadesSaveDiscardAlert(model: model, enabled: true))
        }
        .sheet(item: Binding(
            get: { model.editingRow },
            set: { next in
                if next == nil, let current = model.editingRow {
                    model.discardDraft(current, workspace: model.workspaceID)
                }
            }
        )) { row in
            if let detailID = model.detailID {
                HadesSaveTypedEditor(model: model, row: row, workspace: model.workspaceID,
                                     forceTyped: model.editingTyped, detailID: detailID)
                    .modifier(HadesSaveDiscardAlert(model: model, enabled: true))
            }
        }
        .modifier(HadesSaveDiscardAlert(model: model, enabled: model.editingRow == nil && !showingRecovery))
    }

    @ViewBuilder
    private var recoveryAvailability: some View {
        if !model.sourceIssues.isEmpty || !model.repairTargets.isEmpty || model.repairUnconfirmed {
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
                if !model.repairTargets.isEmpty || model.repairUnconfirmed {
                    TrainerSecondaryActionButton(
                        title: text("hades.saveEditor.recovery.title"), enabled: !model.busy, widthRole: .sheet
                    ) {
                        model.beginRepair()
                        showingRecovery = true
                    }
                }
            }
            .padding(.horizontal, theme.rowHorizontalPadding)
            .padding(.bottom, theme.inlineRowVerticalPadding)
        }
    }

    private var loadedSourceID: String { model.source?.id ?? "" }

    private var sourceOptions: [TrainerSaveEditorDocumentOption] {
        model.sources.map { .init(id: $0.id, title: $0.label) }
    }

    private var targetOptions: [TrainerSaveEditorDocumentOption] {
        model.targets.map { .init(id: $0.id, title: $0.label) }
    }

    private func requestClose() {
        if let closeWindow { closeWindow() }
        else if model.requestClose(.window, decide: { if $0 { dismiss() } }) { dismiss() }
    }

    private var headerBar: some View {
        TrainerSaveEditorWindowHeader(
            title: text("hades.saveEditor.title"),
            subtitle: model.source.map { $0.snapshotId ?? $0.relativePath },
            busy: model.busy || model.queryLoading,
            refreshTitle: text("hades.saveEditor.read"),
            refreshEnabled: !model.busy && loadedSourceID != ""
                && model.sources.contains(where: { $0.id == loadedSourceID }),
            doneTitle: text("host.done"),
            doneEnabled: !model.busy,
            onRefresh: model.requestReadCurrentSource,
            onDone: requestClose
        )
    }

    private var sourceBar: some View {
        HStack(spacing: theme.sectionSpacing) {
            documentPicker(source: true)
            Button { model.refreshInventory() } label: { TrainerGlyph(.refresh) }
                .buttonStyle(.borderless)
                .disabled(model.busy)
                .help(text("hades.saveEditor.source.refreshFiles"))
                .accessibilityLabel(text("hades.saveEditor.source.refreshFiles"))
            Spacer(minLength: 0)
            documentContext
        }
        .padding(.horizontal, theme.rowHorizontalPadding)
        .padding(.vertical, theme.inlineRowVerticalPadding)
    }

    private func documentPicker(source: Bool) -> some View {
        let label = text(source ? "hades.saveEditor.source" : "hades.saveEditor.target")
        let placeholder = text(source ? "hades.saveEditor.selectSource" : "hades.saveEditor.selectTarget")
        let role = source ? "source" : "target"
        let enabled = source ? !model.busy : model.canSelectTarget
        let selection = source
            ? Binding(get: { model.selectedSourceID }, set: model.requestSourceChange)
            : Binding(get: { model.selectedTargetID },
                      set: { model.selectTarget($0, baseline: model.baselineGeneration) })
        return HStack(spacing: theme.compactControlSpacing) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Picker(label, selection: selection) {
                Text(placeholder).tag("")
                ForEach(source ? sourceOptions : targetOptions) { option in
                    Text(option.title).tag(option.id)
                }
            }
            .labelsHidden()
            .trainerPicker(.form, state: enabled ? .interactive : .unavailable)
            .trainerTextEditingCancelRegion(source)
            .accessibilityIdentifier("hades.saveEditor." + role)
        }
    }

    private var workbench: some View {
        HStack(spacing: 0) {
            scopeRail
            Divider()
            VStack(spacing: 0) {
                TrainerSaveEditorWorkbenchBar(
                    search: $model.search,
                    searchPlaceholder: text("hades.saveEditor.search"),
                    clearLabel: text("host.search.clear"),
                    searchEnabled: model.canEditRows,
                    loading: false,
                    onSubmit: { model.query() }
                ) {
                    EmptyView()
                } trailing: {
                    ZStack {
                        if model.queryLoading { TrainerLoadingIndicator() }
                    }
                    .frame(width: 16, height: 16)
                    Button {
                        model.query(offset: model.offset)
                    } label: {
                        TrainerGlyph(.refresh)
                    }
                    .buttonStyle(.borderless)
                    .disabled(!model.canEditRows)
                    .help(text("hades.saveEditor.refreshRows"))
                    .accessibilityLabel(text("hades.saveEditor.refreshRows"))
                }
                saveScopeContext
                Divider()
                results
                if model.offset > 0 || model.offset + model.pageLimit < model.total {
                    Divider()
                    paging
                        .padding(.horizontal, theme.rowHorizontalPadding)
                        .padding(.vertical, theme.inlineRowVerticalPadding)
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var scopeRail: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(model.domains) { domain in
                    if domain == .advanced {
                        Divider().padding(.vertical, theme.compactControlSpacing)
                    }
                    TrainerSectionButton(title: text(domain.titleKey), icon: domain.sectionIcon,
                                         selected: model.domain == domain) {
                        guard model.domain != domain else { return }
                        model.selectDomain(domain)
                    }
                    .accessibilityIdentifier("hades.saveEditor.scope." + domain.rawValue)
                    .accessibilityLabel(text(domain.titleKey))
                    .disabled(!model.canEditRows)
                }
            }
            .padding(.horizontal, theme.sectionSpacing + 2)
            .padding(.vertical, theme.compactControlSpacing)
        }
        .frame(width: 208)
        .trainerSurface(.sidebar)
        .accessibilityLabel(text("hades.saveEditor.domain"))
    }

    @ViewBuilder
    private var documentContext: some View {
        if let source = model.source {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(text(source.kind == "managedBackup"
                        ? "hades.saveEditor.backupSource" : "hades.saveEditor.currentSource"))
                        .font(.caption.weight(.semibold))
                    let identity = (source.snapshotId.map { $0 + " · " } ?? "") + source.id
                    Text(identity)
                        .font(.caption)
                        .truncationMode(.middle)
                        .help(identity)
                        .textSelection(.enabled)
                    Spacer()
                }
                Text("SHA-256 · " + model.sourceSHA256)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            .lineLimit(1)
        }
    }

    @ViewBuilder
    private var saveScopeContext: some View {
        if model.parentID != nil {
            ScrollView(.horizontal) {
                HStack(spacing: theme.compactControlSpacing) {
                    Button(text(model.displayedDomain.titleKey)) { model.browse(nil) }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(text("hades.saveEditor.browse") + " " + text(model.displayedDomain.titleKey))
                        .accessibilityIdentifier("hades.saveEditor.breadcrumb.root")
                    ForEach(model.breadcrumbs) { crumb in
                        Image(systemName: "chevron.right")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Button(crumb.name) { model.browse(crumb.id) }
                            .buttonStyle(.borderless)
                    }
                }
            }
            .disabled(!model.canEditRows)
            .font(.caption)
            .padding(.horizontal, theme.rowHorizontalPadding)
            .padding(.bottom, theme.compactControlSpacing)
        }
        if model.displayedDomain == .advanced {
            TrainerInlineNotice(color: theme.warning) {
                Text(text("hades.saveEditor.advancedWarning"))
                    .font(.caption)
                    .foregroundStyle(theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, theme.rowHorizontalPadding)
            .padding(.bottom, theme.compactControlSpacing)
        }
    }

    private struct Owner: Identifiable {
        let id: String
        let rows: [HadesSaveEditorRow]

        var title: String {
            let first = rows[0]
            return first.owner.isEmpty ? first.name : first.owner
        }
    }

    private var owners: [Owner] {
        var order: [String] = []
        var grouped: [String: [HadesSaveEditorRow]] = [:]
        for row in model.rows {
            if grouped[row.ownerId] == nil { order.append(row.ownerId) }
            grouped[row.ownerId, default: []].append(row)
        }
        return order.map { Owner(id: $0, rows: grouped[$0]!) }
    }

    private var results: some View {
        TrainerSaveEditorResultContainer(
            phase: resultPhase,
            sourcePrompt: text(model.sources.isEmpty ? "hades.saveEditor.noSources" : "hades.saveEditor.selectSource"),
            emptyPrompt: text("hades.saveEditor.empty")
        ) {
            let owners = owners
            let selected = owners.first(where: { $0.id == selectedOwnerID }) ?? owners.first
            HStack(spacing: 0) {
                catalog(owners, selected: selected?.id)
                Divider()
                if let selected {
                    inspector(selected, owners: owners)
                }
            }
            .id(model.baselineGeneration)
        }
    }

    private func catalog(_ owners: [Owner], selected: String?) -> some View {
        let changed = Set(model.review.actions.map(\.id))
        return ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    Text(text(model.displayedDomain.titleKey))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isHeader)
                        .padding(theme.compactControlSpacing)
                    ForEach(owners) { owner in
                        let active = owner.id == selected
                        Button { selectedOwnerID = owner.id } label: {
                            HStack(spacing: theme.compactControlSpacing) {
                                Text(owner.title)
                                    .lineLimit(2)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                if owner.rows.contains(where: { changed.contains($0.id) }) {
                                    TrainerGlyph(.edit).foregroundStyle(theme.accent)
                                        .accessibilityHidden(true)
                                }
                            }
                            .font(.callout.weight(active ? .semibold : .regular))
                            .padding(theme.compactControlSpacing)
                            .trainerSurface(active ? .selected : .canvas, cornerRadius: theme.compactCornerRadius)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(owner.title)
                        .accessibilityLabel(owner.title)
                        .accessibilityIdentifier("hades.saveEditor.owner." + owner.id)
                        .accessibilityAddTraits(active ? .isSelected : [])
                    }
                }
                .padding(theme.compactControlSpacing)
            }
            .onAppear { if let selected { scroll.scrollTo(selected) } }
            .onChange(of: owners.map(\.id)) { _, ids in
                if !ids.contains(where: { $0 == selectedOwnerID }) { selectedOwnerID = nil }
                if let selected { scroll.scrollTo(selected) }
            }
        }
        .frame(width: 238)
    }

    private func inspector(_ selected: Owner, owners: [Owner]) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                if model.displayedDomain == .resources {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(owners) { owner in
                            if owner.id != owners.first?.id { Divider() }
                            ownerFields(owner, showTitle: owner.rows.count > 1)
                                .trainerSurface(owner.id == selected.id ? .raised : .panel)
                        }
                    }
                    .onChange(of: selected.id, initial: true) { _, id in scroll.scrollTo(id) }
                } else {
                    ownerFields(selected, showTitle: selected.rows.count > 1 || selected.title != selected.rows[0].name)
                }
            }
            .id(model.displayedDomain == .resources ? nil : selected.id)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .trainerSurface(.panel)
    }

    private func ownerFields(_ owner: Owner, showTitle: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if showTitle {
                Text(owner.title)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(theme.rowHorizontalPadding)
                Divider()
            }
            ForEach(Array(owner.rows.enumerated()), id: \.element.id) { index, row in
                if !row.group.isEmpty, row.group != owner.title,
                   index == 0 || owner.rows[index - 1].groupId != row.groupId {
                    Text(row.group)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.horizontal, theme.rowHorizontalPadding)
                        .padding(.top, theme.sectionSpacing)
                }
                if index > 0 { Divider().padding(.horizontal, theme.rowHorizontalPadding) }
                HadesSaveEditorField(model: model, row: row, workspace: model.workspaceID)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var paging: some View {
        let count = model.pageLimit > 0 ? model.pageLimit : model.rows.count
        let start = model.total == 0 ? 0 : model.offset + 1
        let end = model.total == 0 ? 0 : min(model.total, model.offset + count)
        return TrainerSaveEditorPagingBar(
            summary: text("hades.saveEditor.pageSummary", arguments: [
                String(start), String(end), String(model.total),
            ]),
            previousTitle: text("hades.saveEditor.previous"),
            nextTitle: text("hades.saveEditor.next"),
            canPrevious: model.canPreviousPage,
            canNext: model.canNextPage,
            onPrevious: model.previousPage,
            onNext: model.nextPage
        )
    }
    private var actionBar: some View {
        let baseline = model.review.baselineGeneration
        let title = text(reviewing ? "hades.saveEditor.browse" : "hades.saveEditor.changes")
        let summary = text("hades.saveEditor.basket.summary", arguments: [
            String(model.review.count), String(model.review.effectCount)
        ])
        return HStack(spacing: theme.sectionSpacing) {
            Button { reviewing.toggle() } label: {
                HStack(spacing: theme.compactControlSpacing) {
                    TrainerGlyph(reviewing ? .book : .checklist)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.callout.weight(.semibold))
                        Text(summary).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("hades.saveEditor.reviewToggle")
            .accessibilityLabel(title)
            .accessibilityValue(summary)
            .disabled(!hasReview || !model.canEditRows)
            Spacer(minLength: 0)
            TrainerSecondaryActionButton(
                title: text("hades.saveEditor.discard"), enabled: hasReview && !model.busy && model.canEditRows,
                widthRole: .sheet
            ) { model.cancel(baseline: baseline) }
            Divider().frame(height: 20)
            documentPicker(source: false)
            TrainerPrimaryActionButton(
                title: text("hades.saveEditor.apply"), enabled: model.canApply, widthRole: .sheet
            ) { model.apply(baseline: baseline) }
        }
        .padding(.horizontal, theme.rowHorizontalPadding)
        .padding(.vertical, theme.inlineRowVerticalPadding)
        .trainerSurface(.panel)
    }

    private var changes: some View {
        let baseline = model.review.baselineGeneration
        return ScrollView {
            VStack(alignment: .leading, spacing: theme.compactControlSpacing) {
                Text(text("hades.saveEditor.changes")).font(.headline).accessibilityAddTraits(.isHeader)
                ForEach(model.review.actions) { action in
                    let inlineRow = action.inlineRow(baseline: baseline)
                    let owner = action.owner.flatMap { $0.isEmpty || $0 == action.name ? nil : $0 }
                    let target = owner.map { $0 + " · " + action.name } ?? action.name
                    let removeLabel = text("hades.saveEditor.basket.remove", arguments: [target])
                    TrainerListCard {
                        VStack(alignment: .leading, spacing: theme.compactControlSpacing / 2) {
                            HStack(alignment: .firstTextBaseline, spacing: theme.compactControlSpacing) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(action.name).font(.subheadline.weight(.semibold))
                                    if let owner = action.owner, !owner.isEmpty, owner != action.name {
                                        Text(owner)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer(minLength: theme.compactControlSpacing)
                                if action.operation == "set",
                                   HadesSaveEditorControlRow.supportsInlineControl(
                                    row: inlineRow,
                                    value: action.typedValue
                                   ) {
                                    HadesSaveEditorControlRow(
                                        model: model,
                                        row: inlineRow,
                                        workspace: model.workspaceID,
                                        identity: "basket:" + action.id,
                                        compactFieldWidth: 155
                                    )
                                }
                                TrainerSecondaryActionButton(
                                    title: text("hades.saveEditor.revise"),
                                    enabled: !model.busy && model.canEditRows,
                                    widthRole: .sheet
                                ) {
                                    model.detail(action.id, baseline: baseline)
                                }
                                Button {
                                    model.unstage(action.id, baseline: baseline)
                                } label: {
                                    TrainerGlyph(.trash)
                                }
                                .buttonStyle(.borderless)
                                .help(removeLabel)
                                .accessibilityLabel(removeLabel)
                                .accessibilityIdentifier("hades.saveEditor.remove." + action.id)
                                .disabled(model.busy || !model.canEditRows)
                            }
                            HadesSaveReviewDelta(id: action.id, name: nil, before: action.before, after: action.after)
                            ForEach(action.effects) { effect in
                                HadesSaveReviewDelta(id: effect.id, name: effect.name,
                                                     before: effect.before, after: effect.after)
                            }
                        }
                    }
                }
            }
            .padding(theme.rowHorizontalPadding)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func applied(_ receipt: HadesSaveEditorReceipt) -> some View {
        let resolvedSource = receipt.source ?? model.source
        let sourceSummary = resolvedSource.map {
            ($0.snapshotId.map { $0 + " · " } ?? "") + $0.relativePath
        } ?? ""
        let mode = text(
            receipt.hot == true
                ? "hades.saveEditor.applyOutcome.mode.hot"
                : "hades.saveEditor.applyOutcome.mode.cold"
        )
        let memory = text(
            receipt.runtimeReloaded
                ? "hades.saveEditor.applyOutcome.memory.reloaded"
                : "hades.saveEditor.applyOutcome.memory.notReloaded"
        )
        return TrainerSaveEditorReceiptPanel(
            title: text("hades.saveEditor.applied"),
            maintenanceWarning: receipt.maintenanceWarning,
            namingWarning: receipt.namingWarning
        ) {
            if !sourceSummary.isEmpty {
                Text(text("hades.saveEditor.applyOutcome.sourceTarget", arguments: [
                    sourceSummary,
                    receipt.target.relativePath,
                ]))
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            } else {
                Text(receipt.target.id).font(.caption).textSelection(.enabled)
            }
            Text(text("hades.saveEditor.applyOutcome.disk", arguments: [mode, memory]))
                .font(.caption)
                .foregroundStyle(.secondary)
            if let backup = receipt.previousSnapshotId {
                Text(text("hades.saveEditor.applyOutcome.recovery", arguments: [backup]))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            Text(text(receipt.hot == true ? "hades.saveEditor.hot" : "hades.saveEditor.loadInGame"))
                .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct HadesSaveReviewDelta: View {
    let id: String
    let name: String?
    let before: String
    let after: String
    @State private var expanded = false
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme

    private func summary(_ value: String) -> String {
        guard value.count > 80 || value.contains("\n") else { return value }
        return value.prefix(60).replacingOccurrences(of: "\n", with: " ") + "…"
    }

    var body: some View {
        let old = summary(before)
        let new = summary(after)
        let long = old != before || new != after
        VStack(alignment: .leading, spacing: theme.compactControlSpacing) {
            HStack(spacing: theme.compactControlSpacing) {
                if let name {
                    Text(name).lineLimit(2).help(name)
                    Spacer()
                }
                Text(old).foregroundStyle(.secondary)
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                Text(new)
                if long {
                    TrainerDisclosureButton(
                        isExpanded: $expanded,
                        expandTitle: localization.string("hades.section.expand"),
                        collapseTitle: localization.string("hades.section.collapse")
                    )
                    .accessibilityIdentifier("hades.saveEditor.deltaDisclosure." + id)
                }
                if name == nil { Spacer() }
            }
            .textSelection(.enabled)
            if long {
                TrainerDisclosure(isExpanded: expanded) {
                    HStack(alignment: .top, spacing: theme.compactControlSpacing) {
                        Text(before).foregroundStyle(.secondary)
                        Image(systemName: "arrow.right").foregroundStyle(.secondary)
                        Text(after)
                    }
                    .font(.caption.monospaced())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                }
            }
        }
        .font(.caption.monospacedDigit())
    }
}

private struct HadesSaveEditorControlRow: View {
    @ObservedObject var model: HadesSaveEditorModel
    let row: HadesSaveEditorRow
    let workspace: String?
    var identity: String? = nil
    var compactFieldWidth: CGFloat? = nil
    var ownsDraft: () -> Bool = { true }
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @State private var focused = false

    private func text(_ key: String) -> String { localization.string(key) }
    private var pending: HadesSaveEditorReview.Action? { model.review.actions.first { $0.id == row.id } }
    private var value: HadesSaveValue? {
        pending?.operation == "set" ? (pending?.typedValue ?? row.typedValue) : row.typedValue
    }
    private var displayValue: String { pending?.after ?? row.displayValue }

    static func supportsInlineControl(row: HadesSaveEditorRow, value: HadesSaveValue?) -> Bool {
        if row.choices?.isEmpty == false { return true }
        switch value {
        case .some(.boolean), .some(.number), .some(.string): return true
        default: return false
        }
    }

    private var warningHelp: String? {
        row.warning.flatMap { $0.isEmpty ? nil : $0 }
    }

    var body: some View {
        if let choices = row.choices, !choices.isEmpty {
            HadesDescriptionPopup(
                label: row.name,
                selection: Binding(
                    get: { choices.firstIndex(where: { $0.value == value }).map(String.init) ?? "" },
                    set: { selected in
                        guard let index = Int(selected), choices.indices.contains(index) else { return }
                        model.stage(row.id, operation: "set", value: choices[index].value.object,
                                    workspace: workspace, baseline: row.baselineGeneration)
                    }
                ),
                groups: [.init(options: choices.enumerated().map { index, choice in
                    .init(id: String(index), title: choice.name,
                          description: HadesDescription.tooltip(choice.descriptions, using: localization))
                })],
                placeholder: displayValue, width: .rowValue, enabled: model.canEdit(row),
                fallbackHelp: warningHelp
            )
        } else if case .some(.boolean(let enabled)) = value {
            TrainerToggleControl(
                title: row.name,
                isOn: enabled,
                enabled: model.canEdit(row),
                helpText: warningHelp ?? row.name
            ) { newValue in
                model.stage(row.id, operation: "set", value: HadesSaveValue.boolean(newValue).object, workspace: workspace, baseline: row.baselineGeneration)
            }
        } else if let scalar = value?.scalarText {
            TrainerTextField(
                title: row.name,
                text: Binding(
                    get: { model.textDrafts[row.id] ?? scalar },
                    set: { draft in
                        guard ownsDraft(), model.pendingExit == nil else { return }
                        model.updateTextDraft(
                            draft == value?.scalarText ? nil : draft,
                            for: row.id,
                            baseline: row.baselineGeneration
                        )
                    }
                ),
                helpText: warningHelp,
                onEditingChanged: {
                    guard ownsDraft() else { return }
                    focused = $0
                    model.editingChanged(row.id, baseline: row.baselineGeneration, active: $0)
                },
                onCommit: { completed in
                    guard ownsDraft(), model.pendingExit == nil else { return completed.text }
                    guard completed.changed else {
                        // A review update can remove this row's staged value
                        // while its native draft remains focused. On unchanged
                        // completion, resume the latest acknowledged value;
                        // failed drafts still belong to the user's correction.
                        if !model.hasFailedDraft(row) {
                            model.updateTextDraft(nil, for: row.id, baseline: row.baselineGeneration)
                        }
                        return model.hasFailedDraft(row) ? completed.text : (value?.scalarText ?? completed.text)
                    }
                    return model.commit(row, text: completed.text, workspace: workspace)
                }
            )
            .id(identity ?? (row.id + ":" + row.baselineGeneration))
            .disabled(!model.canEdit(row))
            .frame(width: compactFieldWidth ?? (row.valueType == "string" ? 280 : 155))
        } else {
            Text(displayValue).font(.caption).lineLimit(3).textSelection(.enabled).frame(maxWidth: 220, alignment: .trailing)
                .help(warningHelp ?? "")
            TrainerSecondaryActionButton(
                title: text("hades.saveEditor.editTyped"),
                enabled: model.canEdit(row),
                widthRole: .sheet,
                helpText: warningHelp
            ) {
                model.detail(row.id, baseline: row.baselineGeneration)
            }
            .accessibilityLabel(localization.string("hades.saveEditor.editTypedNamed", arguments: [row.name]))
        }
    }
}

private struct HadesSaveEditorField: View {
    @ObservedObject var model: HadesSaveEditorModel
    let row: HadesSaveEditorRow
    let workspace: String?
    var ownsDraft: () -> Bool = { true }
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme

    private func text(_ key: String) -> String { localization.string(key) }
    private var pending: HadesSaveEditorReview.Action? { model.review.actions.first { $0.id == row.id } }
    private var value: HadesSaveValue? {
        pending?.operation == "set" ? (pending?.typedValue ?? row.typedValue) : row.typedValue
    }
    private var warningHelp: String? {
        row.warning.flatMap { $0.isEmpty ? nil : $0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TrainerLabeledControlRow(
                title: row.name,
                icon: row.hasChildren ? TrainerSemanticIcon.Tool.saveFolder : .edit,
                tint: theme.accent,
                emphasized: pending != nil,
                helpText: warningHelp ?? ""
            ) {
                HadesSaveEditorControlRow(model: model, row: row, workspace: workspace, ownsDraft: ownsDraft)
                if model.displayedDomain == .advanced && hasNativeControl {
                    TrainerSecondaryActionButton(
                        title: text("hades.saveEditor.editTyped"),
                        enabled: model.canEdit(row),
                        widthRole: .sheet,
                        helpText: warningHelp
                    ) {
                        model.detail(row.id, typed: true, baseline: row.baselineGeneration)
                    }
                    .accessibilityLabel(localization.string("hades.saveEditor.editTypedNamed", arguments: [row.name]))
                }
                if row.hasChildren {
                    Button {
                        model.browse(row.id, baseline: row.baselineGeneration)
                    } label: {
                        Image(systemName: "chevron.right")
                    }
                    .buttonStyle(.borderless)
                    .help(warningHelp.map { text("hades.saveEditor.browse") + "\n" + $0 } ?? text("hades.saveEditor.browse"))
                    .accessibilityLabel(text("hades.saveEditor.browse") + " " + row.name)
                }
                if row.operations.contains("unset") {
                    TrainerOverflowMenu(enabled: model.canEdit(row)) {
                        Button(text("hades.saveEditor.unset"), role: .destructive) {
                            model.stage(row.id, operation: "unset", workspace: workspace, baseline: row.baselineGeneration)
                        }
                    }
                }
            }.disabled(!model.canEdit(row))
            if let lines = row.content {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    VStack(alignment: .leading, spacing: 3) {
                        if !line.speaker.isEmpty { Text(line.speaker).font(.caption.weight(.semibold)) }
                        Text(line.text).font(.callout).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, theme.rowHorizontalPadding)
                }
            }
            if case .some(.string(let content)) = value, content.count > 80 || content.contains("\n") {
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
    private var hasNativeControl: Bool {
        HadesSaveEditorControlRow.supportsInlineControl(row: row, value: value)
    }
}

private struct HadesSaveTypedEditor: View {
    @ObservedObject var model: HadesSaveEditorModel
    let row: HadesSaveEditorRow
    let workspace: String?
    let forceTyped: Bool
    let detailID: UUID
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var json = ""
    @State private var appendKey = "{\"luaType\":\"string\",\"value\":\"\"}"
    @State private var append = false
    @State private var initial = ""
    @State private var initialKey = "{\"luaType\":\"string\",\"value\":\"\"}"
    @State private var initialAppend = false
    @State private var valid = true
    @State private var staging = false
    @State private var closeAfterStage = false
    @State private var discarding = false
    @State private var editing = false
    @State private var editingKey = false
    private func text(_ key: String) -> String { localization.string(key) }
    private var action: HadesSaveEditorReview.Action? { model.review.actions.first { $0.id == row.id } }
    private var ownsDetail: Bool { !discarding && model.detailID == detailID }
    private var proposedDraft: HadesSaveEditorModel.TypedDraft {
        .init(value: json, appendKey: append ? appendKey : nil)
    }
    private var originalDraft: HadesSaveEditorModel.TypedDraft {
        .init(value: initial, appendKey: initialAppend ? initialKey : nil)
    }

    private func retainDraft() {
        guard ownsDetail, model.pendingExit == nil else { return }
        model.retainTypedDraft(proposedDraft == originalDraft ? nil : proposedDraft, openedWith: detailID)
    }

    private func draftBinding(_ binding: Binding<String>) -> Binding<String> {
        Binding(get: { binding.wrappedValue }, set: { value in
            guard ownsDetail, model.pendingExit == nil else { return }
            binding.wrappedValue = value
            retainDraft()
        })
    }

    private var native: Bool {
        if forceTyped { return false }
        if row.choices?.isEmpty == false { return true }
        switch row.typedValue {
        case .some(.boolean), .some(.number), .some(.string): return true
        default: return false
        }
    }
    var body: some View {
        TrainerSheetScaffold(title: row.name, icon: .edit, width: 700) {
            if !row.owner.isEmpty {
                Text(row.owner + " · " + row.group)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } content: {
            VStack(alignment: .leading, spacing: theme.sectionSpacing) {
                if native {
                    HadesSaveEditorField(model: model, row: row, workspace: workspace, ownsDraft: { ownsDetail })
                } else {
                    if let warning = row.warning {
                        Text(warning).font(.caption).foregroundStyle(theme.warning)
                    }
                    TrainerInlineNotice(color: theme.warning) {
                        Text(text("hades.saveEditor.advancedWarning"))
                            .font(.caption)
                            .foregroundStyle(theme.warning)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    let typedEditorHelp = text("hades.saveEditor.typedHelp")
                    if row.operations.contains("append") {
                        TrainerCheckboxControl(
                            title: text("hades.saveEditor.append"),
                            isOn: append,
                            enabled: !staging
                        ) { appending in
                            append = appending; editingKey = false
                            json = appending ? HadesSaveValue.string("").json
                                : ((action?.operation == "set" ? action?.typedValue : nil) ?? row.typedValue ?? .null).json
                            initial = json
                            retainDraft()
                        }
                    }
                    if append {
                        Text(text("hades.saveEditor.key")).font(.caption)
                        TrainerSaveJSONEditorView(
                            title: text("hades.saveEditor.key"),
                            text: draftBinding($appendKey),
                            focused: $editingKey,
                            helpText: typedEditorHelp,
                            onCancel: finishSheet
                        )
                        .frame(height: 70)
                        .overlay(RoundedRectangle(cornerRadius: theme.compactCornerRadius).stroke(theme.accent.opacity(0.35)))
                        .disabled(staging)
                        .help(typedEditorHelp)
                    }
                    TrainerSaveJSONEditorView(
                        title: row.name,
                        text: draftBinding($json),
                        focused: $editing,
                        helpText: typedEditorHelp,
                        onCancel: finishSheet
                    )
                    .frame(minHeight: 280)
                    .overlay(RoundedRectangle(cornerRadius: theme.compactCornerRadius).stroke(theme.accent.opacity(0.35)))
                    .disabled(staging)
                    .help(typedEditorHelp)
                    .onChange(of: editing) { old, current in
                        guard ownsDetail else { return }
                        if old && !current && model.pendingExit == nil { commit() }
                        model.editingChanged(row.id, baseline: row.baselineGeneration, active: current)
                    }
                }
                if !valid {
                    TrainerInlineNotice(color: theme.warning) {
                        Text(text("hades.saveEditor.invalidValue"))
                            .font(.caption)
                            .foregroundStyle(theme.warning)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if let failure = model.failures[row.id] {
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
                .trainerTextEditingCancelRegion()
                if action != nil {
                    TrainerSecondaryActionButton(
                        title: text("hades.remove"),
                        enabled: !model.busy && !staging && model.canEdit(row),
                        widthRole: .sheet
                    ) {
                        guard !model.busy else { return }
                        discarding = true; editing = false; editingKey = false; staging = true
                        model.unstage(row.id, baseline: row.baselineGeneration) { accepted in
                            staging = false
                            if accepted { model.discardDraft(row, workspace: workspace) }
                            else { discarding = false }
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
        .onChange(of: editingKey) { _, active in
            guard ownsDetail else { return }
            model.editingChanged(row.id + ":key", baseline: row.baselineGeneration, active: active)
        }
        .onAppear {
            append = action?.operation == "append"
            appendKey = action?.typedKey?.json ?? appendKey
            json = (action?.typedValue ?? row.typedValue ?? .null).json
            initial = json; initialKey = appendKey; initialAppend = append
        }
    }
    private func finishSheet() {
        guard ownsDetail, model.pendingExit == nil, !model.busy, !staging, model.canEdit(row) else { return }
        if native {
            if !model.hasFailedDraft(row) { model.dismissDetail() }
        } else {
            commit(closeWhenAccepted: true)
        }
        editing = false
        editingKey = false
    }

    private func cancelSheet() {
        guard !model.busy && !staging else { return }
        discarding = true
        editing = false
        editingKey = false
        model.discardDraft(row, workspace: workspace)
    }
    private func commit(closeWhenAccepted: Bool = false) {
        if closeWhenAccepted { closeAfterStage = true }
        guard ownsDetail, model.pendingExit == nil, !staging else { return }
        guard proposedDraft != originalDraft else {
            if closeAfterStage { model.discardDraft(row, workspace: workspace) }; return
        }
        let submittedJSON = json, submittedKey = appendKey, submittedAppend = append
        staging = true
        let enqueued = model.commitJSON(row, text: submittedJSON, appendKey: submittedAppend ? submittedKey : nil, workspace: workspace) { accepted in
            staging = false; valid = accepted
            guard accepted else { closeAfterStage = false; return }
            initial = submittedJSON; initialKey = submittedKey; initialAppend = submittedAppend
            retainDraft()
            if closeAfterStage && json == submittedJSON && appendKey == submittedKey && append == submittedAppend {
                discarding = true; editing = false; editingKey = false
                model.editingChanged(row.id, baseline: row.baselineGeneration, active: false)
                model.editingChanged(row.id + ":key", baseline: row.baselineGeneration, active: false)
                model.dismissDetail()
            }
            closeAfterStage = false
        }
        if !enqueued { staging = false; valid = false; closeAfterStage = false }
    }
}


private struct HadesSaveDiscardAlert: ViewModifier {
    @ObservedObject var model: HadesSaveEditorModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    let enabled: Bool

    func body(content: Content) -> some View {
        content.background(TrainerSaveEditorDiscardSheet(
            presented: enabled && model.pendingExit != nil,
            title: localization.string("host.saveEditor.discardPrompt.title"),
            message: localization.string("host.saveEditor.discardPrompt.message"),
            keep: localization.string("host.saveEditor.discardPrompt.keep"),
            discard: localization.string("host.saveEditor.discardPrompt.discard"),
            cancel: model.keepEditing,
            confirm: model.discardAndContinue
        ).allowsHitTesting(false).accessibilityHidden(true))
    }
}
