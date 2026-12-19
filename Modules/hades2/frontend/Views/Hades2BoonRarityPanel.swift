import SwiftUI
import TrainerCore

struct Hades2BoonRarityPanel: View {
    let model: Hades2TrainerModel
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore

    private func text(_ key: String) -> String {
        localization.string(key)
    }

    private func forceLegendary(enabled: Bool) -> some View {
        TrainerCheckboxControl(
            title: text("hades2.rarity.legendary"), isOn: model.settings.boonForceLegendary, enabled: enabled,
            onChange: { model.setBoonRarity(target: model.settings.boonRarityTarget,
                forceLegendary: $0, forceDuo: model.settings.boonForceDuo) }
        )
        .fixedSize()
        .accessibilityIdentifier("hades2.feature.forceLegendary")
    }

    private func forceDuo(enabled: Bool) -> some View {
        TrainerCheckboxControl(
            title: text("hades2.rarity.duo"), isOn: model.settings.boonForceDuo, enabled: enabled,
            onChange: { model.setBoonRarity(target: model.settings.boonRarityTarget,
                forceLegendary: model.settings.boonForceLegendary, forceDuo: $0) }
        )
        .fixedSize()
        .accessibilityIdentifier("hades2.feature.forceDuo")
    }

    private func forceOptions(enabled: Bool) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                forceLegendary(enabled: enabled)
                forceDuo(enabled: enabled)
            }
            VStack(alignment: .leading, spacing: 4) {
                forceLegendary(enabled: enabled)
                forceDuo(enabled: enabled)
            }
        }
    }

    var body: some View {
        let definition = Hades2CheatCatalog.definition(id: "boonRarityEnabled")!
        let title = definition.label.resolve(using: localization)
        let state = model.featurePresentation(.boonRarityEnabled, enabled: model.settings.boonRarityEnabled)
            .trainerControlState(using: theme, localization: localization)
        return TrainerLabeledControlRow(
            title: title, icon: definition.icon,
            tint: state.indicatorColor, emphasized: state.isOn, opacity: state.opacity
        ) {
            forceOptions(enabled: state.isInteractive && model.settings.boonRarityEnabled)
            Picker(text("hades2.rarity.minimum"), selection: Binding(
                get: { model.settings.boonRarityTarget },
                set: { model.setBoonRarity(target: $0,
                    forceLegendary: model.settings.boonForceLegendary, forceDuo: model.settings.boonForceDuo) }
            )) {
                ForEach(["Common", "Rare", "Epic", "Heroic"], id: \.self) { rarity in
                    Text(text("hades2.rarity." + rarity)).tag(rarity)
                }
            }
            .labelsHidden()
            .trainerPicker(.compactValue, state: state.isInteractive ? .interactive : .unavailable)
            TrainerShortcutBadgeSlot(text: model.shortcutText(.boonRarityEnabled))
            TrainerToggleControl(
                title: title, isOn: model.settings.boonRarityEnabled,
                enabled: state.isInteractive, helpText: state.helpText,
                tint: state.indicatorColor,
                onChange: { model.feature(.boonRarityEnabled, value: $0) }
            )
        }
        .trainerGroupedRows()
    }
}
