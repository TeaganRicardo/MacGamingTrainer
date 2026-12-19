import SwiftUI
import TrainerCore

struct Hades2ChaosGatePanel: View {
    let model: Hades2TrainerModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @State private var editing = false
    @State private var percentage = ""

    private func text(_ key: String) -> String {
        localization.string(key)
    }

    private func synchronize() {
        guard !editing else { return }
        percentage = model.rooms.chaosGateProbability.map { String(format: "%g", $0) } ?? ""
    }

    var body: some View {
        let generation = model.editGeneration
        return Hades2OccurrenceSetting(
            title: text("hades2.chaosGate.probability"),
            icon: .percent,
            input: $percentage,
            hasOverride: model.rooms.chaosGateProbability != nil,
            enabled: model.canEditDesired,
            probabilityLabel: text("hades2.gathering.percent"),
            nativeLabel: text("hades2.gathering.native"),
            resetLabel: text("hades2.gathering.restoreNative"),
            probabilityHelp: text("hades2.chaosGate.explanation") + "\n"
                + text("hades2.chaosGate.lifecycle"),
            onEditingChanged: { editing = $0 },
            onCommit: { completion in
                model.completeTextEdit(.chaosGate, text: completion.text,
                    changed: completion.changed, generation: generation)
                { token in _ = completion.rejected(message: localization.string(token)) }
            },
            onReset: { model.setChaosGateProbability(nil) },
            generateLabel: text("hades2.chaosGate.generate"),
            generateShortcutText: model.shortcutText(.generateChaosGate),
            generateHelp: model.rooms.chaosGateTarget?.reason.map { text($0) }
                ?? (model.rooms.chaosGateTarget == nil
                    ? text("hades2.chaosGate.unavailable.scene")
                    : text("hades2.chaosGate.generateHelp")),
            canGenerate: model.canGenerateChaosGate(for: .presentation),
            onGenerate: { _ = model.generateChaosGate() },
            currentActionOwner: {
                model.rooms.chaosGateTarget?.scopeToken.map {
                    .init(scopeToken: $0, editGeneration: model.editGeneration)
                }
            }
        )
        .environment(\.trainerActionPause, model.settingPause)
        .trainerGroupedRows()
        .environment(\.trainerDraftGeneration, generation)
        .onAppear { synchronize() }
        .onChange(of: model.rooms.chaosGateProbability) { _, _ in synchronize() }
        .onChange(of: model.editGeneration) { _, _ in
            editing = false
            synchronize()
        }
    }
}
