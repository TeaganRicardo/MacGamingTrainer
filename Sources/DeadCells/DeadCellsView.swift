import AppKit
import SwiftUI
import TrainerCore

struct DeadCellsView: View {
    @ObservedObject var model: DeadCellsModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme

    private func text(_ key: String, _ arguments: [String] = []) -> String {
        localization.string(key, arguments: arguments)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.pageSpacing) {
            liveControls.trainerSectionTarget("deadcells.live")
            workshop.trainerSectionTarget("deadcells.workshop")
            saveEditor.trainerSectionTarget("deadcells.save")
        }
    }

    private var liveControls: some View {
        TrainerSection(title: text("deadcells.live.title"), icon: TrainerSemanticIcon.Section.effects) {
            if model.gameRunning || model.live?.phase == "waiting" {
                Button(text("deadcells.live.refresh"), action: model.refreshLive)
                    .disabled(!model.hostActionsEnabled)
            } else {
                Button(text("deadcells.live.launch"), action: model.launchLive)
                    .disabled(!model.hostActionsEnabled)
            }
        } content: {
            VStack(alignment: .leading, spacing: 10) {
                if let error = model.liveError {
                    Text(localization.string(error)).foregroundStyle(.red)
                } else if let live = model.live, live.phase == "ready" {
                    ForEach(live.rows.filter { $0.editable == false }) { field in
                        Text("\(text(field.titleKey)) \(field.value.display)")
                            .foregroundStyle(.secondary)
                    }
                    DeadCellsFieldsView(fields: live.rows.filter { $0.editable == true }, disabled: model.busy,
                                        value: { $0.value }, commit: model.changeLive)
                    if let catalog = model.catalog, !catalog.equipment.isEmpty {
                        Divider()
                        DeadCellsEquipmentSpawn(catalog: catalog, spawned: live.spawnedItem,
                                                spawnedLevel: live.spawnedLevel, disabled: model.busy,
                                                action: model.spawnEquipment)
                    }
                } else {
                    let message = model.gameRunning || model.live?.phase == "waiting"
                        ? "deadcells.live.waitingForRun" : "deadcells.live.description"
                    Text(text(message)).foregroundStyle(.secondary)
                }
            }
            .padding(14)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private var workshop: some View {
        TrainerSection(title: text("deadcells.mod.title"), icon: TrainerSemanticIcon.Section.effects) {
            Button(text("deadcells.mod.select"), action: chooseArchive)
                .disabled(!model.hostActionsEnabled)
        } content: {
            VStack(alignment: .leading, spacing: 12) {
                Text(text("deadcells.mod.description"))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let error = model.workshopError {
                    Text(localization.string(error)).foregroundStyle(.red)
                }
                if let catalog = model.catalog {
                    DeadCellsFieldsView(
                        fields: catalog.rules, disabled: model.busy,
                        value: { model.workshopDraft[$0.id] ?? $0.value },
                        commit: model.changeWorkshop
                    )
                    HStack {
                        Button(text("deadcells.mod.reset"), action: model.resetWorkshop)
                            .disabled(model.workshopDraft.isEmpty || model.busy)
                        Spacer()
                        if let folder = model.exportFolder {
                            Button(text("deadcells.mod.reveal")) {
                                NSWorkspace.shared.activateFileViewerSelecting([folder])
                            }
                        }
                        Button(text("deadcells.mod.export"), action: chooseExportFolder)
                            .buttonStyle(.borderedProminent)
                            .disabled(model.workshopDraft.isEmpty || !model.hostActionsEnabled)
                            .accessibilityIdentifier("deadcells.workshop.export")
                    }
                } else if model.workshopError == nil {
                    TrainerEmptyState(text: text("deadcells.mod.selectPrompt"))
                }
            }
            .padding(14)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private var saveEditor: some View {
        TrainerSection(title: text("deadcells.save.title"), icon: TrainerSemanticIcon.Tool.saveEditor) {
            Button(text("deadcells.save.refresh"), action: model.refreshSources)
                .disabled(!model.hostActionsEnabled)
        } content: {
            DeadCellsSavePanel(model: model)
                .padding(14)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private func chooseArchive() {
        let panel = NSOpenPanel()
        panel.title = text("deadcells.mod.select")
        panel.message = text("deadcells.mod.selectPrompt")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { model.loadWorkshop(from: url) }
    }

    private func chooseExportFolder() {
        let panel = NSOpenPanel()
        panel.title = text("deadcells.mod.export")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { model.export(to: url) }
    }
}

private struct DeadCellsEquipmentSpawn: View {
    let catalog: DeadCellsWorkshopCatalog
    let spawned: String?
    let spawnedLevel: Int?
    let disabled: Bool
    let action: (String, Int) -> Void

    @EnvironmentObject private var localization: TrainerLocalizationStore
    @State private var search = ""
    @State private var selection = ""
    @State private var level = 1

    private func name(_ id: String) -> String {
        catalog.itemNames[id]?[localization.language.rawValue] ?? catalog.itemNames[id]?["en"] ?? id
    }

    var body: some View {
        let visible = catalog.equipment.filter {
            search.isEmpty || name($0).localizedStandardContains(search) || $0.localizedStandardContains(search)
        }.sorted { name($0).localizedStandardCompare(name($1)) == .orderedAscending }
        VStack(alignment: .leading, spacing: 8) {
            TextField(localization.string("deadcells.live.searchEquipment"), text: $search)
                .textFieldStyle(.roundedBorder)
            HStack {
                Picker(localization.string("deadcells.live.equipment"), selection: $selection) {
                    Text(localization.string("deadcells.live.selectEquipment")).tag("")
                    ForEach(visible, id: \.self) { id in Text(name(id)).tag(id) }
                }
                Stepper(localization.string("deadcells.live.equipmentLevel", arguments: [String(level)]),
                        value: $level, in: 1...50)
                Button(localization.string("deadcells.live.spawnEquipment")) { action(selection, level) }
                    .disabled(disabled || !visible.contains(selection))
            }
            if let spawned, let spawnedLevel {
                Label(localization.string("deadcells.live.spawned", arguments: [name(spawned), String(spawnedLevel)]),
                      systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
        }
        .onChange(of: visible) { _, ids in
            if !ids.contains(selection) { selection = "" }
        }
    }
}

private struct DeadCellsSavePanel: View {
    @ObservedObject var model: DeadCellsModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @State private var sourceID = ""
    @State private var confirmingApply = false

    func text(_ key: String, _ arguments: [String] = []) -> String {
        localization.string(key, arguments: arguments)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(text("deadcells.save.description"))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if model.sources.isEmpty {
                TrainerEmptyState(text: text("deadcells.save.empty"))
            } else {
                HStack {
                    Picker(text("deadcells.save.source"), selection: $sourceID) {
                        Text(text("deadcells.save.select")).tag("")
                        ForEach(model.sources) { source in
                            Text(sourceLabel(source)).tag(source.id)
                        }
                    }
                    .disabled(!model.hostActionsEnabled || (model.workspace?.pendingCount ?? 0) > 0)
                    Button(text("deadcells.save.open")) {
                        guard let source = model.sources.first(where: { $0.id == sourceID }) else { return }
                        model.open(source)
                    }
                    .disabled(sourceID.isEmpty || !model.hostActionsEnabled || (model.workspace?.pendingCount ?? 0) > 0)
                }
            }
            if let error = model.saveError {
                Text(localization.string(error)).foregroundStyle(.red)
            }
            if let recovery = model.recoveryPath {
                Button(text("deadcells.save.recovery")) {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: recovery)])
                }
            }
            if let workspace = model.workspace {
                loaded(workspace)
            }
        }
        .onChange(of: model.sources) { _, sources in
            if !sources.contains(where: { $0.id == sourceID }) {
                sourceID = sources.count == 1 ? sources[0].id : ""
            }
        }
        .confirmationDialog(text("deadcells.save.confirm"), isPresented: $confirmingApply, titleVisibility: .visible) {
            Button(text("deadcells.save.apply"), action: model.apply)
        } message: {
            Text(text("deadcells.save.applyMessage", [model.selectedSource?.fileName ?? ""]))
        }
    }

    private func sourceLabel(_ source: DeadCellsSaveSource) -> String {
        if source.rootId == "steam" {
            let account = source.relativePath.split(separator: "/").first.map(String.init) ?? ""
            return text("deadcells.save.cloudSource", [source.fileName, account])
        }
        return text("deadcells.save.localSource", [source.fileName])
    }

    private func loaded(_ workspace: DeadCellsSaveWorkspace) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let source = model.selectedSource {
                Text(sourceLabel(source)).font(.headline)
            }
            ForEach(workspace.warnings, id: \.self) { warning in
                Text(text(warning)).foregroundStyle(.secondary)
            }
            if model.gameRunning {
                Label(text("deadcells.save.quitFirst"), systemImage: "lock")
                    .foregroundStyle(.secondary)
            }
            DeadCellsFieldsView(
                fields: workspace.rows, disabled: !model.canWriteSave,
                nativeNames: model.catalog?.itemNames ?? [:],
                value: \.value, commit: model.stage
            )
            HStack {
                Text(text("deadcells.save.staged", [String(workspace.pendingCount)]))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(text("deadcells.save.discard"), action: model.discard)
                    .disabled(model.busy || workspace.pendingCount == 0)
                Button(text("deadcells.save.apply")) { confirmingApply = true }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canWriteSave || workspace.pendingCount == 0)
                    .accessibilityIdentifier("deadcells.save.apply")
            }
            if let receipt = workspace.receipt {
                Label(text("deadcells.save.applied"), systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .help(receipt.previousSnapshotId)
            }
        }
    }
}

private struct DeadCellsFieldsView: View {
    let fields: [DeadCellsField]
    let disabled: Bool
    var nativeNames: [String: [String: String]] = [:]
    let value: (DeadCellsField) -> DeadCellsValue
    let commit: (DeadCellsField, DeadCellsValue) -> Void

    @EnvironmentObject private var localization: TrainerLocalizationStore
    @State private var page = 0
    @State private var category = ""
    @State private var query = ""
    private let pageSize = 20

    private func title(_ field: DeadCellsField) -> String {
        let title = localization.string(field.titleKey)
        guard let id = field.nativeName else { return title }
        let name = nativeNames[id]?[localization.language.rawValue] ?? id
        return "\(name) · \(title)"
    }

    private var categories: [String] {
        var seen: Set<String> = []
        return fields.map(\.category).filter { seen.insert($0).inserted }
    }

    var body: some View {
        let filtered = fields.filter { field in
            (category.isEmpty || category == field.category) &&
                (query.isEmpty || title(field).localizedStandardContains(query)
                    || (field.nativeName?.localizedStandardContains(query) ?? false))
        }
        let lastPage = max(0, (filtered.count - 1) / pageSize)
        let currentPage = min(page, lastPage)
        let visible = filtered.dropFirst(currentPage * pageSize).prefix(pageSize)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker(localization.string("deadcells.fields.category"), selection: $category) {
                    Text(localization.string("deadcells.fields.all")).tag("")
                    ForEach(categories, id: \.self) { key in
                        Text(localization.string("deadcells.category.\(key)")).tag(key)
                    }
                }
                TextField(localization.string("deadcells.fields.search"), text: $query)
                    .textFieldStyle(.roundedBorder)
            }
            if filtered.isEmpty {
                TrainerEmptyState(text: localization.string("deadcells.fields.empty"))
            }
            ForEach(visible) { field in
                DeadCellsFieldRow(field: field, label: title(field), value: value(field), disabled: disabled) {
                    commit(field, $0)
                }
                if field.id != visible.last?.id { Divider() }
            }
            if lastPage > 0 {
                HStack {
                    Text(localization.string("deadcells.fields.page", arguments: [String(currentPage + 1), String(lastPage + 1)]))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(localization.string("deadcells.fields.previous")) { page = currentPage - 1 }
                        .disabled(currentPage == 0)
                    Button(localization.string("deadcells.fields.next")) { page = currentPage + 1 }
                        .disabled(currentPage == lastPage)
                }
            }
        }
        .onChange(of: category) { _, _ in page = 0 }
        .onChange(of: query) { _, _ in page = 0 }
        .onChange(of: categories) { _, available in
            if !available.contains(category) { category = "" }
        }
    }
}

private struct DeadCellsFieldRow: View {
    let field: DeadCellsField
    let label: String
    let value: DeadCellsValue
    let disabled: Bool
    let commit: (DeadCellsValue) -> Void

    @EnvironmentObject private var localization: TrainerLocalizationStore
    @State private var draft = ""
    @State private var invalid = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(label)
                if invalid {
                    Text(localization.string("deadcells.fields.invalid"))
                        .font(.caption).foregroundStyle(.red)
                }
            }
            Spacer()
            if field.staged == true {
                Image(systemName: "circle.fill")
                    .imageScale(.small)
                    .foregroundStyle(.orange)
                    .accessibilityLabel(localization.string("deadcells.save.stagedLabel"))
            }
            if case .boolean(let enabled) = value {
                Toggle(label, isOn: Binding(get: { enabled }, set: { commit(.boolean($0)) }))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .disabled(disabled)
                    .accessibilityLabel(label)
            } else {
                TextField(label, text: $draft)
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 92)
                    .onSubmit(commitDraft)
                    .onChange(of: draft) { _, _ in invalid = false }
                    .disabled(disabled)
                Button(localization.string("deadcells.fields.set"), action: commitDraft)
                    .disabled(disabled || value.display == draft)
            }
        }
        .onAppear { draft = value.display }
        .onChange(of: value) { _, updated in
            draft = updated.display
            invalid = false
        }
        .accessibilityIdentifier("deadcells.field." + field.id)
    }

    private func commitDraft() {
        guard !disabled, let parsed = field.parse(draft) else {
            invalid = true
            return
        }
        invalid = false
        commit(parsed)
    }
}
