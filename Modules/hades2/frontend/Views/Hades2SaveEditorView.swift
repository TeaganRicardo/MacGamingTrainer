import AppKit
import SwiftUI
import CoreFoundation
import TrainerCore

enum Hades2SaveWorkbenchSection: String, CaseIterable, Identifiable {
    case all
    case story
    case growth
    case resources
    case records
    case advanced

    var id: String { rawValue }
    var icon: TrainerSemanticIcon {
        switch self {
        case .all: return .book
        case .story: return .people
        case .growth: return .layers
        case .resources: return TrainerSemanticIcon.Section.inventory
        case .records: return .chart
        case .advanced: return .branches
        }
    }

    var titleKey: String { "hades2.saveEditor.workbench.section." + rawValue }
}

struct Hades2SaveEditorView: View {
    @StateObject private var model: Hades2SaveEditorModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.trainerCloseToolWindow) private var closeWindow
    @Environment(\.trainerTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var localization: TrainerLocalizationStore

    @State private var reviewing = false
    @State private var selectedEntityID: String?
    @State private var showingRecovery = false
    @State private var advancedEditingEntry: Hades2SaveEditorEntry?
    @State private var retiredDraftsExpanded = false

    init(model: Hades2SaveEditorModel) {
        _model = StateObject(wrappedValue: model)
    }

    static func windowContent(_ model: Hades2SaveEditorModel) -> TrainerToolWindowContent {
        TrainerToolWindowContent(
            canClose: { !model.busy }, approveClose: model.requestClose,
            closeRevision: { model.closeRevision }, onClose: model.close
        ) {
            Hades2SaveEditorView(model: model)
        }
    }

    private func text(_ key: String, arguments: [String] = []) -> String {
        localization.string(key, arguments: arguments)
    }

    private var entities: [Hades2SaveEditorEntity] {
        model.entityResults
    }
    private var hasReview: Bool { model.pendingCount > 0 }
    private var resultPhase: TrainerSaveEditorResultPhase {
        if model.profile.isEmpty { return model.busy ? .loading : .source }
        if model.items.isEmpty { return model.busy || model.querying ? .loading : .empty }
        return .content
    }

    var body: some View {
        VStack(spacing: 0) {
            TrainerSaveEditorWindowHeader(
                title: text("hades2.saveEditor.title"),
                subtitle: model.profile.isEmpty ? nil : model.profile,
                busy: model.busy,
                refreshTitle: text("hades2.saveEditor.source.read"),
                refreshEnabled: !model.busy && !model.profile.isEmpty
                    && model.sourceFiles.contains(where: { $0.id == loadedSourceID }),
                doneTitle: localization.localized("host.done"),
                doneEnabled: !model.busy,
                onRefresh: model.requestReadCurrentSource,
                onDone: requestClose
            )
            Divider()
            HStack(spacing: theme.sectionSpacing) {
                documentPicker(source: true)
                Button { model.refreshFiles() } label: { TrainerGlyph(.refresh) }
                    .buttonStyle(.borderless)
                    .disabled(model.busy)
                    .help(text("hades2.saveEditor.source.refreshFiles"))
                    .accessibilityLabel(text("hades2.saveEditor.source.refreshFiles"))
                Spacer(minLength: 0)
                documentContext
            }
            .padding(.horizontal, theme.rowHorizontalPadding)
            .padding(.vertical, theme.inlineRowVerticalPadding)
            recoveryAvailability
            Divider()
            TrainerSaveEditorFailureBanner(
                failures: model.operationFailures.keys.sorted(by: { $0.rawValue < $1.rawValue }).compactMap { model.operationFailures[$0] }
            )
            TrainerSaveEditorRecoveryBanner(
                message: localization.localized("host.saveEditor.recovery"),
                recoveryPath: model.recoveryPath,
                unresolved: model.recoveryUnresolved
            )
            if reviewing && hasReview {
                reviewList
            } else {
                workbench
            }
            if !model.retiredDrafts.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: theme.compactControlSpacing) {
                    HStack(spacing: theme.compactControlSpacing) {
                        Text(text("hades2.saveEditor.retiredDrafts"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        TrainerDisclosureButton(
                            isExpanded: $retiredDraftsExpanded,
                            expandTitle: text("hades2.section.expand"),
                            collapseTitle: text("hades2.section.collapse")
                        )
                        .accessibilityIdentifier("hades2.saveEditor.retiredDraftsDisclosure")
                    }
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
                if let receipt = model.lastApplyReceipt {
                    Divider()
                    applyReceipt(receipt).transition(.opacity)
                }
            }
            .animation(TrainerMotion.animation(.transientFeedback, reduceMotion: reduceMotion), value: model.lastApplyReceipt)
            Divider()
            actionBar
        }
        .trainerSaveEditorWindow(protectsDrafts: true)
        .animation(TrainerMotion.animation(.transientFeedback, reduceMotion: reduceMotion), value: model.operationFailures)
        .animation(TrainerMotion.animation(.transientFeedback, reduceMotion: reduceMotion), value: model.queryFailure)
        .sheet(item: $advancedEditingEntry) { entry in
            Hades2SaveAdvancedValueView(model: model, entry: entry)
                .modifier(SaveEditorDiscardAlert(model: model, enabled: true))
        }
        .sheet(isPresented: $showingRecovery, onDismiss: {
            model.resetRepairPlan()
            if model.repairReceipt != nil { model.refreshFiles() }
        }) {
            Hades2SaveRecoveryView(model: model)
                .modifier(SaveEditorDiscardAlert(model: model, enabled: true))
        }
        .modifier(SaveEditorDiscardAlert(model: model, enabled: advancedEditingEntry == nil && !showingRecovery))
        .onAppear {
            model.open(language: localization.language)
        }
        .onChange(of: localization.language) { _, language in
            model.setLanguage(language)
        }
        .onChange(of: model.search) { _, _ in
            model.searchChanged()
        }
        .onChange(of: model.pendingCount) { _, count in
            if count == 0 { reviewing = false }
            if count > 0 || model.lastApplyReceipt == nil {
                TrainerSaveEditorAccessibility.announce(text("hades2.saveEditor.review") + " (\(count))")
            }
        }
        .onChange(of: model.lastApplyReceipt) { _, receipt in
            if receipt != nil { TrainerSaveEditorAccessibility.announce(text("hades2.saveEditor.applyOutcome.title")) }
        }
        .onChange(of: model.baselineGeneration) { _, _ in
            reviewing = false
            selectedEntityID = nil
            advancedEditingEntry = nil
            retiredDraftsExpanded = false
        }
        .onChange(of: model.retiredDrafts.isEmpty) { _, empty in
            if empty { retiredDraftsExpanded = false }
        }
    }

    private var targetSelection: Binding<String> {
        Binding<String>(
            get: { model.selectedTargetID },
            set: { identifier in model.selectTarget(identifier) }
        )
    }

    private func documentPicker(source: Bool) -> some View {
        let label = text(source ? "hades2.saveEditor.source.label" : "hades2.saveEditor.target.label")
        let placeholder = text(source ? "hades2.saveEditor.source.choose" : "hades2.saveEditor.target.choose")
        let role = source ? "source" : "target"
        let enabled = !model.busy && (source || model.workspaceID == nil || model.documentCurrent)
        let binding = source
            ? Binding(get: { model.selectedSourceID }, set: model.requestSourceChange)
            : targetSelection
        return HStack(spacing: theme.compactControlSpacing) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Picker(label, selection: binding) {
                Text(placeholder).tag("")
                ForEach(source ? sourceOptions : targetOptions) { option in
                    Text(option.title).tag(option.id)
                }
            }
            .labelsHidden()
            .trainerPicker(.form, state: enabled ? .interactive : .unavailable)
            .trainerTextEditingCancelRegion(source)
            .accessibilityIdentifier("hades2.saveEditor." + role)
        }
    }

    @ViewBuilder
    private var documentContext: some View {
        if !model.sourceRelativePath.isEmpty && !model.sourceSHA256.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(localization.localized(model.snapshotID != nil
                        ? "host.saveEditor.backupSource"
                        : "host.saveEditor.currentSource"))
                        .font(.caption.weight(.semibold))
                    let sourceID = (model.snapshotID.map { $0 + " · " } ?? "") + loadedSourceID
                    Text(sourceID)
                        .font(.caption)
                        .truncationMode(.middle)
                        .help(sourceID)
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
                        title: text("hades2.saveEditor.recovery.title"), enabled: !model.busy,
                        widthRole: .sheet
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

    private var sourceOptions: [TrainerSaveEditorDocumentOption] {
        var options = model.sourceFiles.map {
            TrainerSaveEditorDocumentOption(id: $0.id, title: $0.relativePath)
        }
        if !loadedSourceID.isEmpty && !model.sourceFiles.contains(where: { $0.id == loadedSourceID }) {
            options.append(.init(id: loadedSourceID, title: model.sourceRelativePath))
        }
        return options
    }

    private var targetOptions: [TrainerSaveEditorDocumentOption] {
        var options = model.writeTargets.map {
            TrainerSaveEditorDocumentOption(id: $0.id, title: $0.relativePath)
        }
        if !model.selectedTargetID.isEmpty
            && !model.writeTargets.contains(where: { $0.id == model.selectedTargetID }) {
            options.append(.init(id: model.selectedTargetID, title: selectedTargetLabel))
        }
        return options
    }

    private func requestClose() {
        if let closeWindow { closeWindow() }
        else if model.requestClose(.window, decide: { if $0 { dismiss() } }) { dismiss() }
    }

    private var selectedSection: Hades2SaveWorkbenchSection? {
        switch model.selectedDomain {
        case .entities: return Hades2SaveWorkbenchSection(rawValue: model.selectedScope)
        case .advanced: return .advanced
        default: return nil
        }
    }

    private var workbench: some View {
        HStack(spacing: 0) {
            scopeRail
            Divider()
            VStack(spacing: 0) {
                TrainerSaveEditorWorkbenchBar(
                    search: $model.search,
                    searchPlaceholder: text("hades2.saveEditor.workbench.search"),
                    clearLabel: localization.localized("host.search.clear"),
                    searchEnabled: model.canBrowse,
                    loading: false,
                    onSubmit: model.submitSearch
                ) {
                    EmptyView()
                } trailing: {
                    saveScopeTrailing
                }
                TrainerSaveEditorFailureBanner(
                    failures: model.queryFailure.map { [$0] } ?? [],
                    topPadding: 0,
                    bottomPadding: theme.compactControlSpacing
                )
                if model.selectedDomain == .advanced && !model.advancedPath.isEmpty {
                    Text(advancedLocation)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .textSelection(.enabled)
                        .help(advancedLocation)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, theme.rowHorizontalPadding)
                        .padding(.bottom, theme.compactControlSpacing)
                }
                Divider()
                inlineResults
                if model.offset > 0 || model.offset + Hades2SaveEditorModel.pageSize < model.total {
                    Divider()
                    pagingControls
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
                ForEach(Hades2SaveWorkbenchSection.allCases) { item in
                    if item == .advanced {
                        Divider().padding(.vertical, theme.compactControlSpacing)
                    }
                    TrainerSectionButton(title: text(item.titleKey), icon: item.icon, selected: item == selectedSection) {
                        guard item != selectedSection else { return }
                        if item == .advanced { model.selectDomain(.advanced) }
                        else { model.selectScope(item.rawValue) }
                    }
                    .accessibilityIdentifier("hades2.saveEditor.scope." + item.rawValue)
                    .accessibilityLabel(text(item.titleKey))
                    .disabled(!model.canBrowse
                        || !model.availableDomains.contains(item == .advanced ? .advanced : .entities))
                }
            }
            .padding(.horizontal, theme.sectionSpacing + 2)
            .padding(.vertical, theme.compactControlSpacing)
        }
        .frame(width: 208)
        .trainerSurface(.sidebar)
        .accessibilityLabel(text("hades2.saveEditor.workbench.scope"))
    }

    private var advancedLocation: String {
        model.advancedPath.map { component in
            switch component {
            case .string(let key), .saveContainer(let key): return key
            case .integer(let index): return "[\(index)]"
            case .number(let number): return "[\(number)]"
            case .boolean(let flag): return "[\(flag)]"
            case .typed(let key): return key.json
            }
        }.joined(separator: "  ›  ")
    }

    private var saveScopeTrailing: some View {
        HStack(spacing: theme.compactControlSpacing) {
            // Keep the query indicator from resizing the active search field.
            ZStack {
                if model.querying { TrainerLoadingIndicator() }
            }
            .frame(width: 16, height: 16)
            if model.selectedDomain == .advanced && !model.advancedPath.isEmpty {
                TrainerSecondaryActionButton(
                    title: text("hades2.saveEditor.up"),
                    enabled: model.canBrowse,
                    widthRole: .sheet
                ) {
                    model.leaveAdvanced()
                }
            }
            Button {
                model.query(offset: model.offset)
            } label: {
                TrainerGlyph(.refresh)
            }
            .buttonStyle(.borderless)
            .disabled(!model.canBrowse)
            .help(text("hades2.saveEditor.refreshRows"))
            .accessibilityLabel(text("hades2.saveEditor.refreshRows"))
        }
    }

    private var inlineResults: some View {
        TrainerSaveEditorResultContainer(
            phase: resultPhase,
            sourcePrompt: text(model.sourceFiles.isEmpty
                ? "hades2.saveEditor.source.noneListed" : "hades2.saveEditor.source.choose"),
            emptyPrompt: text("hades2.saveEditor.empty")
        ) {
            let sections = Hades2SaveEditorEntityGrouping.sections(from: entities)
            let ordered = sections.flatMap(\.entities)
            let selected = ordered.first(where: { $0.id == selectedEntityID }) ?? ordered.first
            HStack(spacing: 0) {
                catalog(sections, selected: selected?.id)
                Divider()
                if let selected {
                    inspector(selected, in: ordered)
                }
            }
            .id(model.baselineGeneration)
        }
    }

    private func catalog(_ sections: [Hades2SaveEditorResultSection], selected: String?) -> some View {
        let changed = Set(model.pendingActions.map(\.entryID))
        return ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(sections) { section in
                        HStack(spacing: theme.compactControlSpacing) {
                            TrainerGlyph(section.icon)
                            Text(text(section.titleKey)).accessibilityAddTraits(.isHeader)
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(theme.compactControlSpacing)
                        ForEach(section.entities) { entity in
                            let active = entity.id == selected
                            Button {
                                selectedEntityID = entity.id
                            } label: {
                                HStack(spacing: theme.compactControlSpacing) {
                                    Text(entity.title)
                                        .lineLimit(2)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    if entity.entries.contains(where: { changed.contains($0.id) }) {
                                        TrainerGlyph(.edit).foregroundStyle(theme.accent)
                                            .accessibilityLabel(text("hades2.saveEditor.review"))
                                    }
                                }
                                .font(.callout.weight(active ? .semibold : .regular))
                                .padding(theme.compactControlSpacing)
                                .trainerSurface(active ? .selected : .canvas, cornerRadius: theme.compactCornerRadius)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(entity.title)
                            .accessibilityLabel(entity.title)
                            .accessibilityIdentifier("hades2.saveEditor.entity." + entity.id)
                            .accessibilityAddTraits(active ? .isSelected : [])
                        }
                    }
                }
                .padding(theme.compactControlSpacing)
            }
            .onAppear { if let selected { scroll.scrollTo(selected) } }
            .onChange(of: entities.map(\.id)) { _, ids in
                if !ids.contains(where: { $0 == selectedEntityID }) {
                    selectedEntityID = nil
                }
                if let selected { scroll.scrollTo(selected) }
            }
        }
        .frame(width: 238)
    }

    private func inspector(_ selected: Hades2SaveEditorEntity, in ordered: [Hades2SaveEditorEntity]) -> some View {
        // Small resource edits stay together. Larger objects get the full pane.
        let resources = ordered.filter { $0.entries.first?.domain == "resources" }
        return ScrollViewReader { scroll in
            ScrollView {
                if selected.entries.first?.domain == "resources" {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(resources) { entity in
                            if entity.id != resources.first?.id { Divider() }
                            entityFields(entity)
                                .trainerSurface(entity.id == selected.id ? .raised : .panel)
                        }
                    }
                    .onChange(of: selected.id, initial: true) { _, id in scroll.scrollTo(id) }
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        if selected.entries.first?.domain != "advanced" {
                            Text(selected.title)
                                .font(.headline)
                                .accessibilityAddTraits(.isHeader)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(theme.rowHorizontalPadding)
                            Divider()
                        }
                        entityFields(selected)
                    }
                }
            }
            .id(selected.entries.first?.domain == "resources" ? nil : selected.id)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .trainerSurface(.panel)
    }

    private func entityFields(_ entity: Hades2SaveEditorEntity) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Hades2SaveEditorEntityGrouping.fields(in: entity)) { fields in
                if let title = fields.title {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.horizontal, theme.rowHorizontalPadding)
                        .padding(.top, theme.sectionSpacing)
                }
                ForEach(fields.entries) { entry in
                    if entry.id != fields.entries.first?.id {
                        Divider().padding(.horizontal, theme.rowHorizontalPadding)
                    }
                    inlineEntry(entry, in: entity)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func inlineEntry(
        _ entry: Hades2SaveEditorEntry, in entity: Hades2SaveEditorEntity
    ) -> some View {
        if entry.domain == "advanced" {
            advancedEntry(entry)
                .padding(.horizontal, theme.rowHorizontalPadding)
                .padding(.vertical, theme.inlineRowVerticalPadding)
        } else if entry.domain == "investigate" {
            VStack(alignment: .leading, spacing: theme.compactControlSpacing) {
                Text(fieldTitle(entry, in: entity))
                    .font(.callout)
                ForEach(Array(entry.content.enumerated()), id: \.offset) { _, line in
                    Text(line).font(.callout).textSelection(.enabled)
                }
                if entry.content.isEmpty, let snippet = entry.investigationSnippet {
                    Text(snippet).font(.callout).textSelection(.enabled)
                }
            }
            .padding(.horizontal, theme.rowHorizontalPadding)
            .padding(.vertical, theme.sectionSpacing)
        } else {
            let reasonHelp = !entry.editable
                ? entry.discoveryReason.flatMap { reason -> String? in
                    let resolved = discoveryReason(entry, fallback: reason)
                    return resolved.isEmpty ? nil : resolved
                }
                : nil
            VStack(alignment: .leading, spacing: theme.compactControlSpacing) {
                HStack(spacing: theme.sectionSpacing) {
                    Text(fieldTitle(entry, in: entity))
                        .font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .help(reasonHelp ?? "")
                    if entry.domain == "resources",
                       let action = model.pendingActions.first(where: { $0.entryID == entry.id }) {
                        Text(reviewValue(action.before, for: action))
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Image(systemName: "arrow.right").foregroundStyle(.secondary)
                    }
                    if entry.editable && !entry.mutationKinds.isEmpty {
                        editorControl(entry)
                    } else if entry.valueType != "table" {
                        Text(valueText(entry.value))
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .help(reasonHelp ?? "")
                    }
                }
                ForEach(Array(entry.content.enumerated()), id: \.offset) { _, line in
                    if line != entity.title && line != entry.hostName {
                        Text(line)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
                if let reasonHelp {
                    Text(reasonHelp).font(.caption).foregroundStyle(theme.warning)
                }
                editFailure(entry)
            }
            .padding(.horizontal, theme.rowHorizontalPadding)
            .padding(.vertical, theme.inlineRowVerticalPadding)
        }
    }

    private func fieldTitle(
        _ entry: Hades2SaveEditorEntry, in entity: Hades2SaveEditorEntity
    ) -> String {
        if entry.domain == "resources" { return entry.displayName }
        if entry.displayName == entity.title {
            return text("hades2.saveEditor.value")
        }
        if entry.displayName.hasPrefix(entity.title + " · ") {
            return String(entry.displayName.dropFirst((entity.title + " · ").count))
        }
        if entry.displayName.hasSuffix(" · " + entity.title) {
            return String(entry.displayName.dropLast((" · " + entity.title).count))
        }
        return entry.displayName
    }

    @ViewBuilder
    private func editFailure(_ entry: Hades2SaveEditorEntry) -> some View {
        if let failure = model.editFailures[entry.id] {
            Text(localization.string(failure))
                .font(.caption)
                .foregroundStyle(theme.warning)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(entry.displayName + ": " + localization.string(failure))
        }
    }

    @ViewBuilder
    private func editorControl(
        _ entry: Hades2SaveEditorEntry, identity: String? = nil, warningHelp: String? = nil
    ) -> some View {
        let workspaceID = model.workspaceID
        let draft = draftBinding(for: entry)
        let rowEnabled = model.canUseEntry(entry)
        if entry.domain == "advanced",
           let removed = model.pendingActions.first(where: { $0.entryID == entry.id }), !removed.afterPresent {
            Text(text("hades2.saveEditor.advanced.removed")).font(.caption).foregroundStyle(.secondary)
                .help(warningHelp ?? "")
            if let before = removed.typedBefore, removed.beforePresent {
                TrainerSecondaryActionButton(
                    title: text("hades2.saveEditor.advanced.restore"),
                    enabled: rowEnabled,
                    widthRole: .sheet,
                    helpText: warningHelp
                ) {
                    model.stage(entryID: entry.id, operation: "set", value: before.object, baseline: entry.baselineGeneration)
                }
            }
        } else if entry.domain == "advanced" &&
                    (entry.typedValue != nil || ["table", "binary", "nil"].contains(entry.valueType)) {
            TrainerSecondaryActionButton(
                title: text("hades2.saveEditor.advanced.editValue"),
                enabled: rowEnabled,
                widthRole: .sheet,
                helpText: warningHelp
            ) {
                openAdvancedEditor(entry)
            }
            .accessibilityLabel(text("hades2.saveEditor.advanced.editValueNamed", arguments: [entry.displayName]))
            .accessibilityIdentifier("hades2.saveEditor.editValue." + entry.id)
        } else if entry.id.hasPrefix("dialogueReset:") {
            TrainerSecondaryActionButton(
                title: entry.displayName,
                enabled: rowEnabled,
                widthRole: .sheet,
                helpText: warningHelp
            ) {
                model.stage(entryID: entry.id, operation: "set", value: false, baseline: entry.baselineGeneration)
            }
            .accessibilityIdentifier("hades2.saveEditor.reset." + entry.rawID)
        } else if entry.valueType == "boolean" {
            TrainerToggleControl(
                title: entry.displayName,
                isOn: stagedValue(for: entry)?.base as? Bool ?? false,
                enabled: rowEnabled,
                helpText: warningHelp ?? entry.displayName,
                onChange: { value in
                    guard model.canUseEntry(entry), model.workspaceID == workspaceID else { return }
                    _ = model.completeTextEdit(entry, text: value ? "true" : "false")
                }
            )
        } else if entry.valueType == "enum" && !entry.choiceDescriptions.isEmpty {
            let selected = enumToken(stagedValue(for: entry))
            TrainerNestedPopupButton(
                title: TrainerPopupLabel(primary: entry.choiceNames[selected] ?? enumTitle(selected)),
                entries: entry.choices.map { choice in
                    .item(id: choice, label: TrainerPopupLabel(primary: entry.choiceNames[choice] ?? enumTitle(choice)),
                          enabled: rowEnabled, selected: choice == selected,
                          toolTip: Hades2Presentation.description(entry.choiceDescriptions[choice] ?? [:],
                                                                   using: localization))
                },
                accessibilityLabel: entry.displayName
            ) { choice in
                guard model.canUseEntry(entry), model.workspaceID == workspaceID else { return }
                _ = model.completeTextEdit(entry, text: choice)
            }
            .trainerPicker(.rowValue, state: rowEnabled ? .interactive : .unavailable)
            .help(warningHelp ?? "")
        } else if entry.valueType == "enum" && !entry.choices.isEmpty {
            Picker(
                entry.displayName,
                selection: Binding<String>(
                    get: { enumToken(stagedValue(for: entry)) },
                    set: { choice in
                        guard model.canUseEntry(entry), model.workspaceID == workspaceID else { return }
                        _ = model.completeTextEdit(entry, text: choice)
                    }
                )
            ) {
                ForEach(entry.choices, id: \.self) { choice in
                    Text(entry.choiceNames[choice] ?? enumTitle(choice)).tag(choice)
                }
            }
            .labelsHidden()
            .trainerPicker(.rowValue, state: rowEnabled ? .interactive : .unavailable)
            .help(warningHelp ?? "")
        } else {
            TrainerTextField(
                title: text("hades2.saveEditor.value"),
                text: draft,
                accessibilityLabel: entry.displayName,
                helpText: warningHelp,
                onCommit: { edit in
                    guard model.workspaceID == workspaceID && entry.baselineGeneration == model.baselineGeneration else { return edit.text }
                    return model.completeTextEdit(entry, text: edit.text, changed: edit.changed) { token in
                        _ = edit.rejected(message: localization.string(token))
                    }
                }
            )
            .id(identity ?? (entry.id + ":" + entry.baselineGeneration))
            .disabled(!model.canEditText(entry))
            .frame(width: entry.valueType == "string" ? 280 : 155)
        }
    }

    private func openAdvancedEditor(_ entry: Hades2SaveEditorEntry) {
        guard model.canUseEntry(entry) else { return }
        advancedEditingEntry = entry
    }

    private func browseButton(for entry: Hades2SaveEditorEntry, helpText: String? = nil) -> some View {
        TrainerSecondaryActionButton(
            title: text("hades2.saveEditor.workbench.browse"),
            enabled: model.canUseEntry(entry),
            widthRole: .sheet,
            helpText: helpText
        ) {
            if model.selectedDomain == .discover {
                model.openDiscoveryEntry(entry)
            } else {
                model.enterAdvanced(entry)
            }
        }
    }

    @ViewBuilder
    private func advancedEntry(_ entry: Hades2SaveEditorEntry) -> some View {
        let warningHelp = entry.warning.flatMap { $0.isEmpty ? nil : $0 }
        let reasonHelp = !entry.editable ? entry.discoveryReason.flatMap { $0.isEmpty ? nil : $0 } : nil
        let ambiguousHelp = entry.pathAmbiguous ? text("hades2.saveEditor.ambiguousPath") : nil
        let rowHelp = [warningHelp, reasonHelp, ambiguousHelp].compactMap { $0 }.joined(separator: "\n")
        VStack(alignment: .leading, spacing: theme.compactControlSpacing) {
            Text(entry.displayName)
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .help(rowHelp)
            if let count = entry.childCount {
                Text(text("hades2.saveEditor.childCount", arguments: [String(count)]))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help(rowHelp)
                if !entry.pathAmbiguous {
                    browseButton(for: entry, helpText: warningHelp)
                }
            } else {
                if entry.editable { editorControl(entry, warningHelp: rowHelp.isEmpty ? nil : rowHelp) }
                else {
                    Text(valueText(entry.value))
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                        .help(rowHelp)
                }
                if model.selectedDomain == .discover && !entry.pathAmbiguous {
                    browseButton(for: entry, helpText: warningHelp)
                }
            }
            if entry.editable {
                if entry.childCount != nil { editorControl(entry, warningHelp: rowHelp.isEmpty ? nil : rowHelp) }
                else if !["binary", "nil"].contains(entry.valueType) && entry.typedValue == nil {
                    TrainerSecondaryActionButton(
                        title: text("hades2.saveEditor.advanced.editValue"),
                        enabled: model.canUseEntry(entry),
                        widthRole: .sheet,
                        helpText: rowHelp.isEmpty ? nil : rowHelp
                    ) {
                        openAdvancedEditor(entry)
                    }
                    .accessibilityLabel(text("hades2.saveEditor.advanced.editValueNamed", arguments: [entry.displayName]))
                    .accessibilityIdentifier("hades2.saveEditor.editValue." + entry.id)
                }
                if entry.mutationKinds.contains("unset") {
                    TrainerSecondaryActionButton(
                        title: text("hades2.saveEditor.advanced.removeField"),
                        enabled: model.canUseEntry(entry),
                        widthRole: .sheet,
                        helpText: rowHelp.isEmpty ? nil : rowHelp
                    ) {
                        model.stage(entryID: entry.id, operation: "unset", value: nil, baseline: entry.baselineGeneration)
                    }
                    .accessibilityLabel(text("hades2.saveEditor.advanced.removeFieldNamed", arguments: [entry.displayName]))
                    .accessibilityIdentifier("hades2.saveEditor.unset." + entry.id)
                }
            }
            if let warningHelp {
                Text(warningHelp).font(.caption).foregroundStyle(theme.warning)
            }
            if let reasonHelp {
                Text(reasonHelp).font(.caption).foregroundStyle(theme.warning)
            }
            editFailure(entry)
            if let ambiguousHelp {
                Text(ambiguousHelp).font(.caption).foregroundStyle(theme.warning)
            }
        }
    }

    private var pagingControls: some View {
        TrainerSaveEditorPagingBar(
            summary: pageSummary,
            previousTitle: text("hades2.saveEditor.previousPage"),
            nextTitle: text("hades2.saveEditor.nextPage"),
            canPrevious: model.canPreviousPage,
            canNext: model.canNextPage,
            onPrevious: model.previousPage,
            onNext: model.nextPage
        )
    }

    private var pageSummary: String {
        let start = model.total == 0 ? 0 : model.offset + 1
        let visibleCount = model.selectedDomain == .entities
            ? model.entityResults.count
            : model.items.count
        let end = min(model.offset + visibleCount, model.total)
        return text("hades2.saveEditor.pageSummary", arguments: [
            String(start),
            String(end),
            String(model.total)
        ])
    }

    private var actionBar: some View {
        let baseline = model.baselineGeneration
        let summary = text("hades2.saveEditor.basket.summary", arguments: [
            String(model.pendingCount), String(model.pendingEffectCount)
        ])
        let title = text(reviewing ? "hades2.saveEditor.workbench.browse" : "hades2.saveEditor.review")
        return HStack(spacing: theme.sectionSpacing) {
            Button { reviewing.toggle() } label: {
                HStack(spacing: theme.compactControlSpacing) {
                    TrainerGlyph(reviewing ? .book : .checklist)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.callout.weight(.semibold))
                        Text(summary)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("hades2.saveEditor.reviewToggle")
            .accessibilityLabel(title)
            .accessibilityValue(summary)
            .disabled(!hasReview || !model.canBrowse)
            Spacer(minLength: 0)
            TrainerSecondaryActionButton(
                title: text("hades2.saveEditor.cancelChanges"),
                enabled: hasReview && !model.busy && model.documentCurrent,
                widthRole: .sheet
            ) { model.cancel(baseline: baseline) }
            Divider().frame(height: 20)
            documentPicker(source: false)
            TrainerPrimaryActionButton(
                title: text("hades2.saveEditor.apply"),
                enabled: model.canApply,
                widthRole: .sheet
            ) { model.apply(baseline: baseline) }
        }
        .padding(.horizontal, theme.rowHorizontalPadding)
        .padding(.vertical, theme.inlineRowVerticalPadding)
        .trainerSurface(.panel)
    }

    private var reviewList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: theme.compactControlSpacing) {
                Text(text("hades2.saveEditor.review")).font(.headline).accessibilityAddTraits(.isHeader)
                ForEach(model.pendingActions) { action in
                    stagedAction(action)
                }
            }
            .padding(theme.rowHorizontalPadding)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func stagedAction(_ action: Hades2SaveEditorAction) -> some View {
        let target = action.entityName.isEmpty || action.entityName == action.name
            ? action.name : action.entityName + " · " + action.name
        let removeLabel = text("hades2.saveEditor.basket.remove", arguments: [target])
        TrainerListCard {
            VStack(alignment: .leading, spacing: theme.compactControlSpacing) {
                HStack(spacing: theme.compactControlSpacing) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(action.name)
                            .font(.callout.weight(.medium))
                            .lineLimit(1)
                        if action.entityName != action.name {
                            Text(action.entityName)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: theme.compactControlSpacing)
                    editorControl(
                        action.editorEntry,
                        identity: "basket:" + action.entryID
                    )
                    Button {
                        model.unstage(entryID: action.entryID, baseline: action.baselineGeneration)
                    } label: {
                        TrainerGlyph(.trash)
                    }
                    .buttonStyle(.borderless)
                    .help(removeLabel)
                    .accessibilityLabel(removeLabel)
                    .accessibilityIdentifier("hades2.saveEditor.remove." + action.entryID)
                    .disabled(!model.canUseEntry(action.editorEntry))
                }
                if let host = action.hostName, !action.content.contains(host) {
                    Text(host).font(.callout).textSelection(.enabled)
                }
                ForEach(Array(action.content.enumerated()), id: \.offset) { _, line in
                    Text(line).font(.callout).textSelection(.enabled)
                }
                editFailure(action.editorEntry)
                SaveReviewDelta(
                    id: action.entryID, name: nil,
                    before: action.domain == "advanced"
                        ? typedReviewValue(action.typedBefore, present: action.beforePresent)
                        : reviewValue(action.before, for: action),
                    after: action.domain == "advanced"
                        ? typedReviewValue(action.typedAfter, present: action.afterPresent)
                        : reviewValue(action.after, for: action)
                )
                .font(.caption.monospacedDigit())
                if !action.effects.isEmpty {
                    VStack(alignment: .leading, spacing: theme.compactControlSpacing / 2) {
                        ForEach(action.effects) { effect in
                            SaveReviewDelta(
                                id: effect.entryID, name: effect.name ?? effect.rawID,
                                before: effect.beforeDisplay ?? reviewValue(
                                    effect.before, operation: effect.operation, domain: effect.domain
                                ),
                                after: effect.afterDisplay ?? reviewValue(
                                    effect.after, operation: effect.operation, domain: effect.domain
                                )
                            )
                            .font(.caption2.monospacedDigit())
                        }
                    }
                    .padding(.leading, theme.sectionSpacing)
                }
            }
        }
    }

    private func applyReceipt(_ receipt: Hades2SaveEditorApplyReceipt) -> some View {
        let mode = text(
            receipt.hot
                ? "hades2.saveEditor.applyOutcome.mode.hot"
                : "hades2.saveEditor.applyOutcome.mode.cold"
        )
        let memory = text(
            receipt.runtimeReloaded
                ? "hades2.saveEditor.applyOutcome.memory.reloaded"
                : "hades2.saveEditor.applyOutcome.memory.notReloaded"
        )
        return TrainerSaveEditorReceiptPanel(
            title: text("hades2.saveEditor.applyOutcome.title"),
            maintenanceWarning: receipt.maintenanceWarning,
            namingWarning: receipt.namingWarning
        ) {
            Text(text("hades2.saveEditor.applyOutcome.sourceTarget", arguments: [
                receipt.source,
                receipt.target
            ]))
            .font(.caption)
            .foregroundStyle(.secondary)
            Text(text("hades2.saveEditor.applyOutcome.disk", arguments: [mode, memory]))
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(text("hades2.saveEditor.applyOutcome.recovery", arguments: [
                receipt.previousSnapshotID
            ]))
            .font(.caption)
            .foregroundStyle(.secondary)
            Text(text("hades2.saveEditor.applyOutcome.laterSave"))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
    }

    private var selectedTargetLabel: String {
        if let file = model.writeTargets.first(where: { $0.id == model.selectedTargetID }) {
            return file.relativePath
        }
        let components = model.selectedTargetID.split(
            separator: "/", maxSplits: 1, omittingEmptySubsequences: false
        )
        return components.count == 2 ? String(components[1]) : model.selectedTargetID
    }

    private var loadedSourceID: String { model.loadedSourceID }

    private func reviewValue(
        _ value: AnyHashable?, for action: Hades2SaveEditorAction
    ) -> String {
        if action.operation == "setEnum", value != nil {
            let raw = enumToken(value)
            return action.choiceNames[raw] ?? enumTitle(raw)
        }
        return reviewValue(value, operation: action.operation, domain: action.domain)
    }

    private func typedReviewValue(_ value: Hades2SaveTypedValue?, present: Bool) -> String {
        guard present else { return text("hades2.saveEditor.advanced.removed") }
        return value?.json ?? "—"
    }

    private func reviewValue(
        _ value: AnyHashable?, operation: String, domain: String
    ) -> String {
        if operation == "setEnum", let raw = value?.base as? String {
            return enumTitle(raw)
        }
        if let number = value?.base as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
            let bool = number.boolValue
            if domain == "dialogue" || domain == "flags" {
                return text(bool ? "hades2.saveEditor.true" : "hades2.saveEditor.false")
            }
            return text(bool
                        ? "hades2.saveEditor.workbench.yes"
                        : "hades2.saveEditor.workbench.no")
        }
        return valueText(value)
    }

    // All controls project the backend-acknowledged requested action, including
    // after the user changes search scope/page and the source row is reloaded.
    private func stagedValue(for entry: Hades2SaveEditorEntry) -> AnyHashable? {
        model.pendingActions.first(where: { $0.entryID == entry.id })?.after ?? entry.value
    }

    private func draftBinding(for entry: Hades2SaveEditorEntry) -> Binding<String> {
        let workspaceID = model.workspaceID
        return Binding(
            get: { model.textDrafts[entry.id] ?? valueText(stagedValue(for: entry)) },
            set: { if model.workspaceID == workspaceID && entry.baselineGeneration == model.baselineGeneration {
                model.retainTextDraft($0, for: entry)
            } }
        )
    }

    private func enumTitle(_ value: String) -> String {
        switch value {
        case "Unlocked": return text("hades2.saveEditor.quest.unlocked")
        case "Complete": return text("hades2.saveEditor.quest.complete")
        case "CashedOut": return text("hades2.saveEditor.quest.cashedOut")
        default: return value
        }
    }

    private func enumToken(_ value: AnyHashable?) -> String {
        guard let value else { return "" }
        return (value.base as? String) ?? String(describing: value.base)
    }



    private func discoveryReason(_ entry: Hades2SaveEditorEntry, fallback: String) -> String {
        guard let code = entry.discoveryReasonCode else { return fallback }
        if entry.domain == "investigate" || entry.domain == "dialogue" {
            return text("hades2.saveEditor.investigate.block." + code)
        }
        let known = [
            "editable", "editableAbsent", "readOnly", "unknownRaw",
            "ambiguousOwner", "unsupportedOwner", "ambiguousRaw", "knownAbsent",
            "rewardClaimed", "starterWeapon", "baseWeaponRequired", "giftHistoryLinked",
            "familiarUpgradeOwnerUnsupported", "noIndependentToolSelection"
        ]
        return known.contains(code)
            ? text("hades2.saveEditor.discovery.reason." + code)
            : fallback
    }

    private func valueText(_ value: AnyHashable?) -> String { Hades2SaveEditorModel.displayText(value) }
}

private struct SaveReviewDelta: View {
    let id: String
    let name: String?
    let before: String
    let after: String
    @State private var expanded = false
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore

    private func preview(_ value: String) -> String {
        guard value.count > 80 || value.contains("\n") else { return value }
        if value.hasPrefix("{") && value.contains("\"luaType\"") {
            return localization.string("hades2.saveEditor.advanced.typedValue")
        }
        return value.prefix(60).replacingOccurrences(of: "\n", with: " ") + "…"
    }

    var body: some View {
        let old = preview(before)
        let new = preview(after)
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
                        expandTitle: localization.string("hades2.section.expand"),
                        collapseTitle: localization.string("hades2.section.collapse")
                    )
                    .accessibilityIdentifier("hades2.saveEditor.deltaDisclosure." + id)
                }
                if name == nil { Spacer() }
            }
            if long {
                TrainerDisclosure(isExpanded: expanded) {
                    HStack(alignment: .top, spacing: theme.compactControlSpacing) {
                        expandedValue(before, preview: old, secondary: true)
                        Image(systemName: "arrow.right").foregroundStyle(.secondary)
                        expandedValue(after, preview: new, secondary: false)
                    }
                    .font(.caption.monospaced())
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    @ViewBuilder
    private func expandedValue(_ value: String, preview: String, secondary: Bool) -> some View {
        if value != preview {
            SaveReviewSelectableValue(value: value, secondary: secondary, expanded: expanded)
        } else {
            Text(value)
                .foregroundStyle(secondary ? .secondary : .primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Give expanded raw values AppKit's native selection and copy behavior,
/// including on OS versions where SwiftUI Text only exposes an AX label.
private struct SaveReviewSelectableValue: NSViewRepresentable {
    let value: String
    let secondary: Bool
    let expanded: Bool

    func makeNSView(context: Context) -> NSTextView {
        let view = NSTextView(usingTextLayoutManager: false)
        view.isEditable = false
        view.isRichText = false
        view.drawsBackground = false
        view.isHorizontallyResizable = false
        view.isVerticallyResizable = false
        view.textContainerInset = .zero
        view.textContainer!.lineFragmentPadding = 0
        return view
    }

    func updateNSView(_ view: NSTextView, context: Context) {
        if view.string != value {
            view.string = value
            let size = NSFont.preferredFont(forTextStyle: .caption1, options: [:]).pointSize
            view.font = .monospacedSystemFont(ofSize: size, weight: .regular)
        }
        view.textColor = secondary ? .secondaryLabelColor : .labelColor
        view.isSelectable = expanded
        view.setAccessibilityElement(expanded)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextView, context: Context) -> CGSize? {
        let proposedWidth = proposal.width ?? 360
        let width = proposedWidth.isFinite ? max(150, proposedWidth) : 360
        let container = nsView.textContainer!
        let size = NSSize(width: width, height: .greatestFiniteMagnitude)
        if container.containerSize != size { container.containerSize = size }
        let layout = nsView.layoutManager!
        layout.ensureLayout(for: container)
        return CGSize(width: width, height: ceil(layout.usedRect(for: container).height))
    }
}

private struct SaveEditorDiscardAlert: ViewModifier {
    @ObservedObject var model: Hades2SaveEditorModel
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
