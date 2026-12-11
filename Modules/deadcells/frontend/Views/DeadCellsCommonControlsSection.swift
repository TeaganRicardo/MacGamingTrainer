import SwiftUI
import TrainerCore

/// Common Controls uses one numbered group, followed by Game Speed.
struct DeadCellsCommonControlsSection: View {
    let model: DeadCellsModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme

    var body: some View {
        let section = DeadCellsWorkbenchSection.common
        TrainerSection(title: localization.string(section.titleKey), icon: section.icon) {
            VStack(spacing: 1) {
                ForEach(DeadCellsPlannedFunctions.commonToggles) { toggle in
                    switch toggle {
                    case .infiniteHealth:
                        let cheat = DeadCellsCheats.infiniteHealth
                        TrainerCheatToggleRow(
                            definition: cheat,
                            state: model.featurePresentation(cheat)
                                .trainerControlState(using: theme, localization: localization),
                            shortcutText: model.shortcutText(.infiniteHealth)
                        ) {
                            model.toggle(cheat)
                        }
                    case .planned(let function):
                        switch function.id {
                        case DeadCellsPlannedFunctions.freezeTimer.id:
                            TrainerFeatureToggleRow(
                                title: localization.string(function.titleKey), icon: function.icon,
                                state: model.freezeTimerPresentation.trainerControlState(using: theme, localization: localization),
                                shortcutText: model.shortcutText(.freezeTimer),
                                action: model.toggleFreezeTimer
                            )
                        case DeadCellsPlannedFunctions.invincibility.id, DeadCellsPlannedFunctions.noMalaise.id,
                             DeadCellsPlannedFunctions.noSkillCooldowns.id, DeadCellsPlannedFunctions.invisible.id,
                             DeadCellsPlannedFunctions.rapidFire.id, DeadCellsPlannedFunctions.infiniteGold.id, DeadCellsPlannedFunctions.infiniteCells.id,
                             DeadCellsPlannedFunctions.infiniteAmmo.id:
                            DeadCellsLiveToggleRow(model: model, function: function)
                        default:
                            DeadCellsPlannedToggleRow(model: model, function: function)
                        }
                    }
                }
            }
            .trainerShortcutBadgeLane(DeadCellsPlannedFunctions.commonToggles.map { toggle in
                switch toggle {
                case .infiniteHealth: model.shortcutText(.infiniteHealth)
                case .planned(let function):
                    switch function.id {
                    case DeadCellsPlannedFunctions.invincibility.id, DeadCellsPlannedFunctions.freezeTimer.id,
                         DeadCellsPlannedFunctions.noMalaise.id, DeadCellsPlannedFunctions.noSkillCooldowns.id,
                         DeadCellsPlannedFunctions.invisible.id, DeadCellsPlannedFunctions.rapidFire.id,
                         DeadCellsPlannedFunctions.infiniteGold.id, DeadCellsPlannedFunctions.infiniteCells.id, DeadCellsPlannedFunctions.infiniteAmmo.id:
                        model.runShortcutText(function.id)
                    default:
                        DeadCellsShortcutStore.plannedShortcutText(function)
                    }
                }
            })
            .trainerGroupedRows()
            DeadCellsGameSpeedRow(model: model)
        }
        .trainerSectionTarget(section.id)
    }
}

/// Game Speed is a desired setting, so it stays editable without the game.
private struct DeadCellsGameSpeedRow: View {
    let model: DeadCellsModel
    @EnvironmentObject private var localization: TrainerLocalizationStore

    @State private var editing = false
    @State private var input = DeadCellsGameSpeed.text(DeadCellsGameSpeed.defaultValue)
    @State private var preview: String?

    var body: some View {
        let definition = DeadCellsCheats.gameSpeed
        let enabled = model.desiredUnavailableReason == nil
        TrainerTimeWarpRow(
            title: definition.label.resolve(using: localization),
            icon: definition.icon,
            helpText: definition.help?.resolve(using: localization) ?? "",
            input: inputBinding,
            sliderValue: sliderValue,
            mapping: model.liveReady
                ? .anchoredLogarithmic(
                    values: [0.25, 0.5, 1, 2, 3],
                    step: 0.05,
                    detents: [0.5, 1, 2],
                    magnetDistance: 0.10,
                    settleDistance: 0.04
                )
                : TrainerTimeWarpRow.defaultMapping,
            placeholder: DeadCellsGameSpeed.text(DeadCellsGameSpeed.defaultValue),
            accessibilityLabel: localization.string("deadcells.feature.gameSpeed"),
            accessibilityHint: localization.string("deadcells.feature.gameSpeed.help"),
            enabled: enabled,
            emphasized: enabled,
            decreaseShortcut: model.shortcutText(.decreaseGameSpeed),
            increaseShortcut: model.shortcutText(.increaseGameSpeed),
            onEditingChanged: { editing = $0 },
            onCommit: { model.gameSpeedCompletion($0, localization: localization) },
            onPreviewValue: { value in
                preview = value.map(model.gameSpeedText)
                if value == nil && !editing { input = model.gameSpeedText(model.gameSpeed) }
            }
        )
        .onChange(of: model.gameSpeed, initial: true) { _, value in
            if preview == nil && !editing { input = model.gameSpeedText(value) }
        }
    }

    private var inputBinding: Binding<String> {
        Binding(
            get: { preview ?? input },
            set: {
                preview = nil
                input = $0
            }
        )
    }

    private var sliderValue: Binding<Double> {
        Binding(
            get: { Double(input) ?? model.gameSpeed },
            set: { value in
                preview = nil
                guard model.desiredUnavailableReason == nil else { return }
                input = model.gameSpeedText(value)
                model.setGameSpeed(value)
            }
        )
    }
}
