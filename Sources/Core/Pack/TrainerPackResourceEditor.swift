import SwiftUI

/// Uses the same count field, grouped native picker and lock as the built-in
/// editors; only the verified directory and returned readings vary by pack.
struct TrainerPackResourceEditor: View {
    let model: TrainerPackModel
    let editor: GamePackWorkbench.ResourceEditor
    typealias Item = GamePackWorkbench.ResourceCatalog.Item

    @EnvironmentObject private var localization: TrainerLocalizationStore
    @State private var search = ""
    @State private var selection = ""
    @State private var revealedItem: String?
    @State private var focused: String?
    @State private var drafts = TrainerObservedDrafts<String>()

    private struct Choices: Equatable {
        let visible: [String]
        let reported: [String]
    }

    private func sections(_ matching: [Item], in catalog: GamePackWorkbench.ResourceCatalog?) -> [TrainerPickerSection<Item>] {
        let grouped = Dictionary(grouping: matching, by: \.group)
        return (catalog?.groups ?? []).enumerated().compactMap { index, group in
            grouped[group.id].map { .init(id: index, title: group.names[localization.language.rawValue]!, items: $0) }
        }
    }
    /// The menu reads every item's amount when it opens. The panel itself follows only the selected one.
    private func label(_ item: Item) -> TrainerPopupLabel {
        let reading = model.resourceReading(editor, item: item.id)
        let count = reading?.value?.readingText
        let locked = reading?.locked == true ? editor.lockedText.map { localization.string($0) } : nil
        return .init(primary: item.names[localization.language.rawValue]!, metadata: [count, locked].compactMap { $0 })
    }

    private func repairSelection(_ choices: Choices) {
        let visible = choices.visible, reported = choices.reported
        // An explicitly revealed item can still be browsed without a live reading.
        if let revealedItem, visible.contains(revealedItem) { selection = revealedItem; return }
        revealedItem = nil
        if visible.contains(selection) && (reported.isEmpty || reported.contains(selection)) { return }
        if let first = reported.first { selection = first; return }
        selection = editor.initialItem.flatMap { visible.contains($0) ? $0 : nil } ?? visible.first ?? ""
    }

    var body: some View {
        let item = selection
        let catalog = model.resourceCatalog(editor)
        let matching = model.searchIndex.items(matching: .init(catalog: search), editorID: editor.id, catalog: catalog)
        let visible = matching.map(\.id)
        let reported = editor.preferReported ? visible.filter { model.hasAmount($0, in: editor) } : []
        let selected = catalog?.items.first { $0.id == item }
        let observation = model.resourceReading(editor, item: item)
        let observed = observation?.value?.numberText ?? ""
        let readings = selected == nil ? [:] : [item: observed]
        let menuOwner = model.resourceCatalogIdentity(editor)
        let generation = model.resourceGeneration(editor, item: item)
        let lockGeneration = model.resourceLockGeneration(editor, item: item)
        let reason = model.resourceIssue(editor, item: item)
        return TrainerResourceEditor(
            title: localization.string(editor.title), icon: .declared(selected?.icon ?? editor.icon),
            search: Binding(get: { search }, set: { revealedItem = nil; search = $0 }),
            selection: Binding(get: { selection }, set: { picked in
                guard model.resourceCatalogIdentity(editor) == menuOwner,
                      model.searchIndex.items(matching: .init(catalog: search), editorID: editor.id,
                          catalog: model.resourceCatalog(editor)).contains(where: { $0.id.utf8.elementsEqual(picked.utf8) })
                else { return }
                revealedItem = nil
                selection = picked
            }),
            amount: $drafts.binding(item, default: observed),
            sections: sections(matching, in: catalog), enabled: reason == nil,
            preserveDisabledDraft: observation?.value != nil && observation?.issue == nil,
            lock: editor.lock.map { _ in
                TrainerMetricFeatureLock(title: localization.string(editor.title),
                                          state: model.resourceLockPresentation(editor, item: item),
                                          help: localization.localized("host.lock.currentValue"),
                                          accessibilityIdentifier: "trainer.resource." + editor.id + ".lock") {
                    guard selection == item else { return }
                    guard let locked = observation?.locked else { return }
                    model.toggleResourceLock(editor, item: item, locked: locked, generation: lockGeneration)
                }
            },
            identifierPrefix: "trainer.resource." + editor.id, catalogIdentity: menuOwner,
            itemLabel: { $0.names[localization.language.rawValue]! }, popupItemLabel: label,
            itemDescription: { $0.descriptions?[localization.language.rawValue] },
            onEditingChanged: TrainerTextField.editingTracker($focused, equals: item),
            onCommit: { input in
                guard selection == item, generation == model.resourceGeneration(editor, item: item) else {
                    return model.resourceReading(editor, item: selection)?.value?.numberText ?? ""
                }
                return input.finished(showing: model.resourceReading(editor, item: item)?.value?.numberText ?? "",
                    localization: localization, parse: { try editor.count.parse($0) }) {
                    model.setResource(editor, item: item, to: $0, generation: generation)
                }
            }
        )
        .environment(\.trainerDraftGeneration, generation)
        .environment(\.trainerUnavailableFieldHelp, reason.map { localization.string($0) })
        .onChange(of: model.resourceReveal(editor), initial: true) { _, reveal in
            guard let reveal, let item = model.consumeResourceReveal(editor, reveal) else { return }
            revealedItem = item
            search = ""
            selection = item
        }
        .onChange(of: Choices(visible: visible, reported: reported), initial: true) { _, choices in
            repairSelection(choices)
        }
        .onChange(of: selection) { _, _ in focused = nil }
        .trainerObservedDrafts($drafts, observed: readings, releasingLostFocus: $focused)
        .trainerResetDrafts($drafts, focus: $focused, on: generation, to: readings)
    }
}
