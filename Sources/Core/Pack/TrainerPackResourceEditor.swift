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

    private var catalog: GamePackWorkbench.ResourceCatalog? { model.resourceCatalog(editor) }
    private var matching: [Item] {
        let items = catalog?.items ?? []
        guard !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return items }
        return TrainerWorkbenchSearch.matches(search, entries: items, terms: \.searchTerms)
    }
    private var selected: Item? { catalog?.items.first { $0.id == selection } }
    private var readings: [String: String] {
        guard let selected else { return [:] }
        return [selected.id: model.resourceReading(editor, item: selected.id)?.value?.numberText ?? ""]
    }
    private var sections: [TrainerPickerSection<Item>] {
        let grouped = Dictionary(grouping: matching, by: \.group)
        return (catalog?.groups ?? []).enumerated().compactMap { index, group in
            grouped[group.id].map { .init(id: index, title: group.names[localization.language.rawValue]!, items: $0) }
        }
    }
    private func label(_ item: Item) -> TrainerPopupLabel {
        let reading = model.resourceReading(editor, item: item.id)
        let count = reading?.value?.numberText
        let locked = reading?.locked == true ? editor.lockedText.map { localization.string($0) } : nil
        return .init(primary: item.names[localization.language.rawValue]!, metadata: [count, locked].compactMap { $0 })
    }

    private func repairSelection(_ visible: [String]) {
        // An explicitly revealed item can still be browsed without a live reading.
        if let revealedItem, visible.contains(revealedItem) { selection = revealedItem; return }
        revealedItem = nil
        let reported = visible.filter { model.resourceReading(editor, item: $0)?.value != nil }
        if visible.contains(selection) && (!editor.preferReported || reported.isEmpty || reported.contains(selection)) { return }
        if editor.preferReported, let first = reported.first { selection = first; return }
        selection = editor.initialItem.flatMap { visible.contains($0) ? $0 : nil } ?? visible.first ?? ""
    }

    var body: some View {
        let item = selection
        let observation = model.resourceReading(editor, item: item)
        let observed = observation?.value?.numberText ?? ""
        let generation = model.resourceGeneration(editor, item: item)
        let lockGeneration = model.resourceLockGeneration(editor, item: item)
        let reason = model.resourceIssue(editor, item: item)
        return TrainerResourceEditor(
            title: localization.string(editor.title), icon: .declared(selected?.icon ?? editor.icon),
            search: Binding(get: { search }, set: { revealedItem = nil; search = $0 }),
            selection: Binding(get: { selection }, set: { revealedItem = nil; selection = $0 }),
            amount: $drafts.binding(item, default: observed),
            sections: sections, enabled: reason == nil, preserveDisabledDraft: observation?.value != nil && observation?.issue == nil,
            lock: editor.lock.map { _ in
                TrainerResourceLock(locked: observation?.locked == true, enabled: model.resourceIssue(editor, item: item, lock: true) == nil) {
                    guard selection == item else { return }
                    guard let locked = observation?.locked else { return }
                    model.toggleResourceLock(editor, item: item, locked: locked, generation: lockGeneration)
                }
            },
            identifierPrefix: "trainer.resource." + editor.id,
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
        .onChange(of: model.resourceReveals[editor.id], initial: true) { _, reveal in
            guard let reveal, let item = model.consumeResourceReveal(editor, reveal) else { return }
            revealedItem = item
            search = ""
            selection = item
        }
        .onChange(of: matching.map(\.id), initial: true) { _, visible in repairSelection(visible) }
        .onChange(of: editor.preferReported ? matching.filter { model.resourceReading(editor, item: $0.id)?.value != nil }.map(\.id) : []) { _, _ in
            repairSelection(matching.map(\.id))
        }
        .onChange(of: selection) { _, _ in focused = nil }
        .trainerObservedDrafts($drafts, observed: readings, releasingLostFocus: $focused)
        .trainerResetDrafts($drafts, focus: $focused, on: generation, to: readings)
    }
}
