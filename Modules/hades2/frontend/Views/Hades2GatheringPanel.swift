import SwiftUI
import TrainerCore

struct Hades2GatheringPanel: View {
    let model: Hades2TrainerModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @State private var focusedFamily: Hades2GatheringFamily?
    @State private var percentages: [Hades2GatheringFamily: String] = [:]

    private func text(_ key: String) -> String {
        localization.string(key)
    }

    private func synchronize(_ families: [Hades2GatheringFamily] = Hades2GatheringFamily.allCases) {
        for family in families where focusedFamily != family {
            percentages[family] = model.rooms.gatheringProbabilities[family].map { String(format: "%g", $0) } ?? ""
        }
    }

    var body: some View {
        let generation = model.editGeneration
        return VStack(spacing: 1) {
            ForEach(Hades2GatheringFamily.allCases) { family in
                Hades2OccurrenceSetting(
                    title: text(family.titleKey),
                    identifier: "trainer.hades2.gathering." + family.rawValue,
                    icon: family.icon,
                    input: Binding(
                        get: { percentages[family] ?? "" },
                        set: { percentages[family] = $0 }
                    ),
                    hasOverride: model.rooms.gatheringProbabilities[family] != nil,
                    enabled: model.canEditDesired,
                    nativeLabel: text("hades2.gathering.native"),
                    resetLabel: text("hades2.gathering.restoreNative"),
                    probabilityHelp: text("hades2.gathering.explanation") + "\n" + text(family.collectionKey),
                    onEditingChanged: TrainerTextField.editingTracker($focusedFamily, equals: family),
                    onCommit: { completion in
                        model.completeTextEdit(.gathering(family), text: completion.text,
                            changed: completion.changed, generation: generation)
                        { token in _ = completion.rejected(message: localization.string(token)) }
                    },
                    onReset: { model.setGatheringProbability(family, probability: nil) },
                    generateLabel: text("hades2.gathering.generate"),
                    generateShortcutText: model.shortcutText(family.shortcutAction),
                    generateHelp: model.rooms.gatheringTargets[family]?.reason.map { text($0) }
                        ?? (model.rooms.gatheringTargets[family] == nil
                            ? text("hades2.gathering.unavailable.scene")
                            : text("hades2.gathering.generateHelp")),
                    canGenerate: model.canGenerateGathering(family, for: .presentation),
                    onGenerate: { _ = model.generateGathering(family) },
                    currentActionOwner: {
                        model.rooms.gatheringTargets[family]?.scopeToken.map {
                            .init(scopeToken: $0, editGeneration: model.editGeneration)
                        }
                    }
                )
            }
        }
        .trainerShortcutBadgeLane(Hades2GatheringFamily.allCases.map { model.shortcutText($0.shortcutAction) })
        .environment(\.trainerActionPause, model.settingPause)
        .trainerGroupedRows()
        .environment(\.trainerDraftGeneration, generation)
        .onAppear { synchronize() }
        .onChange(of: model.editGeneration) { _, _ in
            focusedFamily = nil
            synchronize()
        }
        .onChange(of: model.rooms.gatheringProbabilities) { previous, current in
            synchronize(Hades2GatheringFamily.allCases.filter { previous[$0] != current[$0] })
        }
    }
}
