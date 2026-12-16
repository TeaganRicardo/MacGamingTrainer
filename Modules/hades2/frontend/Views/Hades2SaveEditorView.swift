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
    var titleKey: String { "hades2.saveEditor.workbench.section." + rawValue }
}

struct Hades2SaveEditorView: View {
    @StateObject private var model: Hades2SaveEditorModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.trainerCloseToolWindow) private var closeWindow
    @Environment(\.trainerTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var localization: TrainerLocalizationStore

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
            documentBar
            documentContext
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
            TrainerSaveEditorWorkbenchBar(
                search: $model.search,
                searchPlaceholder: text("hades2.saveEditor.workbench.search"),
                clearLabel: localization.localized("host.search.clear"),
                searchEnabled: !model.busy && model.documentCurrent,
                loading: model.querying,
                onSubmit: model.submitSearch
            ) {
                saveScopePicker
            } trailing: {
                saveScopeTrailing
            }
            TrainerSaveEditorFailureBanner(
                failures: model.queryFailure.map { [$0] } ?? [],
                topPadding: 0,
                bottomPadding: theme.compactControlSpacing
            )
            Divider()
            TrainerSaveEditorWorkspace(
                identity: model.baselineGeneration.map(AnyHashable.init),
                hasReview: hasReview,
                busy: model.busy,
                showsPaging: model.offset > 0 || model.offset + Hades2SaveEditorModel.pageSize < model.total
            ) {
                inlineResults
            } paging: {
                pagingControls
            } review: {
                reviewDrawer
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
        }
        .trainerSaveEditorWindow()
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
            if count > 0 || model.lastApplyReceipt == nil {
                TrainerSaveEditorAccessibility.announce(text("hades2.saveEditor.review") + " (\(count))")
            }
        }
        .onChange(of: model.lastApplyReceipt) { _, receipt in
            if receipt != nil { TrainerSaveEditorAccessibility.announce(text("hades2.saveEditor.applyOutcome.title")) }
        }
        .onChange(of: model.baselineGeneration) { _, _ in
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

    private var documentBar: some View {
        TrainerSaveEditorDocumentBar(
            sourceLabel: text("hades2.saveEditor.source.label"),
            sourcePlaceholder: text("hades2.saveEditor.source.choose"),
            sourceSelection: Binding(get: { model.selectedSourceID }, set: model.requestSourceChange),
            sources: sourceOptions,
            sourceEnabled: !model.busy,
            sourceRefreshTitle: text("hades2.saveEditor.source.refreshFiles"),
            onRefreshSources: { model.refreshFiles() },
            targetLabel: text("hades2.saveEditor.target.label"),
            targetPlaceholder: text("hades2.saveEditor.target.choose"),
            targetSelection: targetSelection,
            targets: targetOptions,
            targetEnabled: !model.busy && (model.workspaceID == nil || model.documentCurrent)
        )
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
                    Text((model.snapshotID.map { $0 + " · " } ?? "") + loadedSourceID)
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
        }
    }

    @ViewBuilder
    private var recoveryAvailability: some View {
        if !model.sourceIssues.isEmpty || !model.repairTargets.isEmpty || model.repairUnconfirmed {
            VStack(alignment: .leading, spacing: theme.compactControlSpacing) {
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

    private var saveScopePicker: some View {
        TrainerNestedPopupButton(
            title: TrainerPopupLabel(primary: text((selectedSection ?? .all).titleKey)),
            entries: Hades2SaveWorkbenchSection.allCases.map { item in
                .item(
                    id: item.rawValue,
                    label: TrainerPopupLabel(primary: text(item.titleKey)),
                    enabled: model.availableDomains.contains(item == .advanced ? .advanced : .entities),
                    selected: selectedSection == item
                )
            },
            accessibilityLabel: text("hades2.saveEditor.workbench.scope"),
            accessibilityIdentifier: "hades2.saveEditor.scope"
        ) { rawValue in
            guard let item = Hades2SaveWorkbenchSection(rawValue: rawValue), selectedSection != item else { return }
            if item == .advanced {
                model.selectDomain(.advanced)
            } else {
                model.selectScope(item.rawValue)
            }
        }
        .trainerPicker(.rowValue, state: model.busy || !model.documentCurrent ? .unavailable : .interactive)
    }

    private var saveScopeTrailing: some View {
        HStack(spacing: theme.compactControlSpacing) {
            if model.selectedDomain == .advanced && !model.advancedPath.isEmpty {
                TrainerSecondaryActionButton(
                    title: text("hades2.saveEditor.up"),
                    enabled: !model.busy && model.documentCurrent,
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
            .disabled(!model.documentCurrent || model.busy)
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
            ScrollView {
                LazyVStack(alignment: .leading, spacing: theme.pageSpacing) {
                    ForEach(Hades2SaveEditorEntityGrouping.sections(from: entities)) { resultSection in
                        TrainerSection(title: text(resultSection.titleKey), icon: resultSection.icon) {
                            ForEach(resultSection.entities) { entity in
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(entity.title)
                                        .font(.headline)
                                        .accessibilityAddTraits(.isHeader)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal, theme.rowHorizontalPadding)
                                        .padding(.vertical, theme.sectionSpacing)
                                        .trainerSurface(.subtle)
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
                                .trainerSurface(.panel, cornerRadius: theme.panelCornerRadius)
                                .trainerGroupedRows()
                            }
                        }
                    }
                }
                .padding(.horizontal, theme.rowHorizontalPadding)
                .padding(.vertical, theme.sectionSpacing)
            }
        }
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

    private var reviewDrawer: some View {
        let baseline = model.baselineGeneration
        return VStack(alignment: .leading, spacing: theme.controlPadding) {
            TrainerSaveEditorReviewHeader(
                title: text("hades2.saveEditor.review"),
                subtitle: text("hades2.saveEditor.basket.summary", arguments: [
                    String(model.pendingCount),
                    String(model.pendingEffectCount),
                ]),
                discardTitle: text("hades2.saveEditor.cancelChanges"),
                discardEnabled: !model.busy && model.documentCurrent,
                applyTitle: text("hades2.saveEditor.apply"),
                applyEnabled: model.canApply,
                onDiscard: { model.cancel(baseline: baseline) },
                onApply: { model.apply(baseline: baseline) }
            )
            Text(text("hades2.saveEditor.workbench.target", arguments: [
                model.hasWriteTarget ? selectedTargetLabel : text("hades2.saveEditor.target.choose")
            ]))
            .font(.caption)
            .foregroundStyle(.secondary)
            ScrollView {
                VStack(spacing: theme.compactControlSpacing) {
                    ForEach(model.pendingActions) { action in
                        stagedAction(action)
                    }
                }
            }
        }
        .padding(.horizontal, theme.rowHorizontalPadding)
        .padding(.vertical, theme.inlineRowVerticalPadding)
        .trainerSurface(.panel)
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
                HStack(spacing: theme.compactControlSpacing) {
                    Text(action.domain == "advanced"
                         ? typedReviewValue(action.typedBefore, present: action.beforePresent)
                         : reviewValue(action.before, for: action))
                    .foregroundStyle(.secondary)
                    Image(systemName: "arrow.right")
                        .foregroundStyle(.secondary)
                    Text(action.domain == "advanced"
                         ? typedReviewValue(action.typedAfter, present: action.afterPresent)
                         : reviewValue(action.after, for: action))
                    Spacer()
                }
                .font(.caption.monospacedDigit())
                if !action.effects.isEmpty {
                    VStack(alignment: .leading, spacing: theme.compactControlSpacing / 2) {
                        ForEach(action.effects) { effect in
                            HStack(spacing: theme.compactControlSpacing) {
                                Text(effect.name ?? effect.rawID)
                                    .lineLimit(1)
                                Spacer()
                                Text(effect.beforeDisplay ?? reviewValue(
                                    effect.before,
                                    operation: effect.operation,
                                    domain: effect.domain
                                ))
                                .foregroundStyle(.secondary)
                                Image(systemName: "arrow.right")
                                    .foregroundStyle(.secondary)
                                Text(effect.afterDisplay ?? reviewValue(
                                    effect.after,
                                    operation: effect.operation,
                                    domain: effect.domain
                                ))
                            }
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

private struct SaveEditorDiscardAlert: ViewModifier {
    @ObservedObject var model: Hades2SaveEditorModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    let enabled: Bool

    func body(content: Content) -> some View {
        content.background(SaveEditorDiscardSheet(
            presented: enabled && model.pendingExit != nil,
            title: localization.string("hades2.saveEditor.discardPrompt.title"),
            message: localization.string("hades2.saveEditor.discardPrompt.message"),
            keep: localization.string("hades2.saveEditor.discardPrompt.keep"),
            discard: localization.string("hades2.saveEditor.discardPrompt.discard"),
            cancel: model.keepEditing,
            confirm: model.discardAndContinue
        ).allowsHitTesting(false).accessibilityHidden(true))
    }
}

// Attach to the active document or Advanced sheet. AppKit's field editor
// owns its caret selection; restoring the actual editor avoids committing
// unsubmitted text as a side effect of keeping the document.
private struct SaveEditorDiscardSheet: NSViewRepresentable {
    let presented: Bool
    let title: String
    let message: String
    let keep: String
    let discard: String
    let cancel: () -> Void
    let confirm: () -> Void

    final class Anchor: NSView {
        var presenting = false
    }

    func makeNSView(context: Context) -> Anchor { Anchor() }

    func updateNSView(_ view: Anchor, context: Context) {
        guard presented, !view.presenting, let window = view.window else { return }
        view.presenting = true
        let editor = window.firstResponder as? NSTextView
        let field = editor?.isFieldEditor == true ? editor?.delegate as? NSTextField : nil
        let selection = editor?.selectedRange()
        DispatchQueue.main.async { [weak view, weak window, weak field] in
            guard let view, let window, view.window === window else { return }
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = message
            alert.addButton(withTitle: keep)
            alert.addButton(withTitle: discard).hasDestructiveAction = true
            alert.beginSheetModal(for: window) { [weak view, weak field, weak window] result in
                if result == .alertSecondButtonReturn {
                    view?.presenting = false
                    confirm()
                } else {
                    // AppKit restores its sheet responder after the callback.
                    // Restore editing afterwards, while the pending decision
                    // still prevents an intervening blur from staging the text.
                    DispatchQueue.main.async {
                        if let field, let window, field.window === window, window.makeFirstResponder(field),
                           let selection, let restoredEditor = field.currentEditor() {
                            restoredEditor.selectedRange = selection
                        }
                        view?.presenting = false
                        cancel()
                    }
                }
            }
        }
    }
}
