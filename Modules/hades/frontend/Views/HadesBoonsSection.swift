import SwiftUI
import TrainerCore

struct HadesBoonsSection: View {
    let model: HadesTrainerModel
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme

    private func text(_ key: String) -> String { localization.string(key) }

    private func featureState(_ feature: HadesFeature) -> TrainerFeatureControlState {
        model.featurePresentation(feature).trainerControlState(using: theme, localization: localization)
    }

    var body: some View {
        TrainerSection(title: text(HadesWorkbenchSection.boons.titleKey),
                       icon: HadesWorkbenchSection.boons.icon) {
            boonRarityPanel
            HadesCurrentEffectsPanel(model: model)
            HadesBoonAcquisitionPanel(model: model)
            let definition = HadesCheatCatalog.definition(id: "openSellTraits")!
            let available = model.shortcutUnavailableReason(.openSellTraits, forDisplay: true) == nil
            TrainerCheatOneShotRow(
                definition: definition,
                title: .key("hades.purgingPool"),
                tint: available ? theme.accent : theme.inactive,
                emphasized: available
            ) {
                TrainerShortcutBadgeSlot(text: definition.shortcutID.flatMap(HadesShortcutAction.init(rawValue:)).flatMap(model.shortcutText))
            } actionButton: {
                TrainerSecondaryActionButton(
                    title: text("hades.open"),
                    enabled: model.canOpenSellTraitsAction,
                    widthRole: .compactRow,
                    helpText: model.shortcutUnavailableReason(.openSellTraits).map { localization.string($0) }
                ) { _ = model.openSellTraits() }
            }
            .environment(\.trainerKeepsActionAppearance, available && model.defersActionDimming)
            .trainerGroupedRows()
        }
        .trainerSectionTarget(HadesWorkbenchSection.boons.id)
    }

    private var boonRarityPanel: some View {
        let definition = HadesFeature.boonRarityEnabled.cheatDefinition
        let title = definition.label.resolve(using: localization)
        let controlState = featureState(.boonRarityEnabled)
        let forceReason = model.forcedRarityUnavailableReason
        let forceHelp = forceReason.map { localization.string($0) } ?? ""
        return TrainerLabeledControlRow(
            title: title,
            icon: definition.icon,
            tint: controlState.indicatorColor,
            emphasized: controlState.isOn,
            opacity: controlState.opacity,
            helpText: definition.help?.resolve(using: localization) ?? ""
        ) {
            HStack(spacing: 8) {
                TrainerCheckboxControl(
                    title: text("hades.rarity.forceLegendary"),
                    isOn: model.effectiveBoonForceLegendary,
                    enabled: forceReason == nil,
                    onChange: model.setBoonForceLegendary
                )
                .help(forceHelp)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityIdentifier("hades.feature.forceLegendary")
                TrainerCheckboxControl(
                    title: text("hades.rarity.forceDuo"),
                    isOn: model.effectiveBoonForceDuo,
                    enabled: forceReason == nil,
                    onChange: model.setBoonForceDuo
                )
                .help(forceHelp)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityIdentifier("hades.feature.forceDuo")
            }
            Picker(text("hades.minimumRarity"), selection: Binding(
                get: { model.effectiveBoonRarityTarget },
                set: model.setBoonRarityTarget
            )) {
                ForEach(["Common", "Rare", "Epic", "Heroic"], id: \.self) { rarity in
                    Text(text("hades.rarity.\(rarity)")).tag(rarity)
                }
            }
            .labelsHidden()
            .trainerPicker(.compactValue, state: model.canEditIntent ? .interactive : .unavailable)
            .help(model.intentUnavailableReason.map { localization.string($0) } ?? "")
            TrainerShortcutBadgeSlot(text: model.shortcutText(.boonRarityEnabled))
            TrainerToggleControl(
                title: title,
                isOn: model.isEnabled(.boonRarityEnabled),
                enabled: controlState.isInteractive,
                helpText: controlState.helpText,
                tint: controlState.indicatorColor,
                onChange: { model.setFeature(.boonRarityEnabled, value: $0) }
            )
        }
        .trainerGroupedRows()
    }
}
