import AppKit
import SwiftUI
import TrainerCore

struct DeadCellsWorkshopView: View {
    @StateObject private var model: DeadCellsWorkshopModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @Environment(\.trainerCloseToolWindow) private var closeWindow
    @State private var search = ""
    @State private var category = ""
    @State private var archiveToOpen: URL?
    @State private var confirmArchive = false

    init(model: DeadCellsWorkshopModel) { _model = StateObject(wrappedValue: model) }

    private func text(_ key: String) -> String { localization.string(key) }
    private var rules: [DeadCellsField] { model.catalog?.rules ?? [] }

    var body: some View {
        VStack(spacing: 0) {
            TrainerSaveEditorWindowHeader(
                title: text("deadcells.mod.title"), subtitle: model.catalog?.sourcePath,
                busy: model.busy, refreshTitle: text("deadcells.mod.select"), refreshEnabled: model.backendReady && !model.busy,
                doneTitle: text("host.done"), doneEnabled: !model.busy,
                onRefresh: chooseArchive, onDone: { closeWindow?() }
            )
            TrainerSaveEditorFailureBanner(failures: [model.error].compactMap { $0 })
            Divider()
            if model.catalog != nil {
                controls
            } else if model.busy {
                TrainerLoadingIndicator().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                TrainerEmptyState(text: text("deadcells.mod.selectPrompt"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            if let folder = model.exportFolder {
                TrainerSaveEditorReceiptPanel(title: text("deadcells.mod.exported"), maintenanceWarning: nil, namingWarning: nil) {
                    HStack {
                        Text(folder.path).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        Spacer()
                        TrainerSecondaryActionButton(title: text("deadcells.mod.reveal"), enabled: !model.busy, widthRole: .sheet) {
                            NSWorkspace.shared.activateFileViewerSelecting([folder])
                        }
                    }
                }
            }
            footer
        }
        .trainerSaveEditorWindow()
        .onAppear {
            if model.catalog == nil { model.load() }
        }
        .onChange(of: model.catalog?.sourcePath) { category = ""; search = "" }
        .onChange(of: model.backendReady) {
            if model.backendReady && model.catalog == nil { model.load() }
        }
        .confirmationDialog(text("deadcells.mod.changeSource"), isPresented: $confirmArchive) {
            Button(text("deadcells.mod.openArchive"), role: .destructive) {
                if let archiveToOpen { model.load(from: archiveToOpen, discardDraft: true) }
                archiveToOpen = nil
            }
            Button(text("host.cancel"), role: .cancel) { archiveToOpen = nil }
        } message: {
            Text(text("deadcells.mod.discardOnChange"))
        }
    }

    private var controls: some View {
        let categories = Array(Set(rules.map(\.category))).sorted()
        let visible = rules.filter { (category.isEmpty || $0.category == category) && $0.matches(search, using: localization) }
        return VStack(spacing: 0) {
            TrainerSaveEditorWorkbenchBar(
                search: $search, searchPlaceholder: text("deadcells.fields.search"),
                clearLabel: text("host.search.clear"), searchEnabled: model.canEdit, loading: false, onSubmit: {}
            ) {
                Picker(text("deadcells.fields.category"), selection: $category) {
                    Text(text("deadcells.fields.all")).tag("")
                    ForEach(categories, id: \.self) { key in Text(text("deadcells.category.\(key)")).tag(key) }
                }
                .labelsHidden()
                .trainerPicker(.form, state: model.canEdit ? .interactive : .unavailable)
            } trailing: {
                EmptyView()
            }
            Divider()
            if visible.isEmpty {
                TrainerEmptyState(text: text("deadcells.fields.empty"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(visible) { field in
                            DeadCellsWorkshopField(field: field, value: model.draft[field.id] ?? field.value,
                                                   enabled: model.canEdit) { model.change(field, value: $0) }
                            Divider()
                        }
                    }
                }
            }
        }
    }

    private var footer: some View {
        HStack {
            Text(text("deadcells.mod.description")).fixedSize(horizontal: false, vertical: true)
            Spacer()
            TrainerSecondaryActionButton(title: text("deadcells.mod.reset"),
                                         enabled: !model.draft.isEmpty && !model.busy, widthRole: .sheet,
                                         action: model.reset)
            TrainerPrimaryActionButton(title: text("deadcells.mod.export"),
                                       enabled: model.canExport, widthRole: .sheet,
                                       action: chooseFolder)
                .accessibilityIdentifier("deadcells.workshop.export")
        }
        .padding(.horizontal, theme.rowHorizontalPadding)
        .padding(.vertical, theme.inlineRowVerticalPadding)
    }

    private func chooseArchive() {
        let panel = NSOpenPanel()
        panel.title = text("deadcells.mod.select")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if model.requiresDiscardConfirmation(for: url) {
            archiveToOpen = url
            confirmArchive = true
        } else {
            model.load(from: url)
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.title = text("deadcells.mod.export")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url { model.export(to: url) }
    }
}

private struct DeadCellsWorkshopField: View {
    let field: DeadCellsField
    let value: DeadCellsValue
    let enabled: Bool
    let change: (DeadCellsValue) -> Void
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var draft = ""
    @State private var editing = false

    var body: some View {
        let title = localization.string(field.titleKey)
        TrainerLabeledControlRow(title: title, icon: TrainerSemanticIcon.Concept.controls,
                                 tint: value.matches(field.value) ? theme.inactive : theme.accent, emphasized: false) {
            if case .boolean(let on) = value {
                TrainerToggleControl(title: title, isOn: on, enabled: enabled, onChange: { change(.boolean($0)) })
            } else {
                TrainerNumberField(text: $draft, placeholder: value.display, accessibilityLabel: title,
                                   width: theme.inlineFieldWidth, enabled: enabled, onEditingChanged: { editing = $0 },
                                   onCommit: { completion in
                    guard completion.changed else { return value.display }
                    guard let parsed = field.parse(completion.text) else {
                        return completion.rejected(message: localization.string("deadcells.fields.invalid"), restoring: value.display)
                    }
                    change(parsed)
                    return parsed.display
                })
            }
        }
        .onChange(of: value, initial: true) { _, next in
            if !editing { draft = next.display }
        }
    }
}
