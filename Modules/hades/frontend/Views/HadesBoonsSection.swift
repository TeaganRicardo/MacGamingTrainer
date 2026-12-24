import SwiftUI
import TrainerCore

struct HadesBoonsSection: View {
    let model: HadesModel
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
            let reason = model.shortcutUnavailableReason(.openSellTraits, for: .presentation)
            TrainerCheatOneShotRow(
                definition: definition,
                title: .key("hades.purgingPool"),
                tint: reason == nil ? theme.accent : theme.inactive,
                emphasized: reason == nil
            ) {
                TrainerShortcutBadgeSlot(text: definition.shortcutID.flatMap(HadesShortcutAction.init(rawValue:)).flatMap(model.shortcutText))
            } actionButton: {
                TrainerSecondaryActionButton(
                    title: text("hades.open"),
                    enabled: reason == nil,
                    widthRole: .compactRow,
                    helpText: reason.map { localization.string($0) },
                    accessibilityLabel: text("hades.purgingPool") + ", " + text("hades.open")
                ) { _ = model.openSellTraits() }
            }
            .environment(\.trainerActionPause, model.settingPause)
            .trainerGroupedRows()
        }
        .trainerSectionTarget(HadesWorkbenchSection.boons.id)
    }

    private func forceLegendary(enabled: Bool, help: String) -> some View {
        TrainerCheckboxControl(
            title: text("hades.rarity.forceLegendary"),
            isOn: model.settings.effectiveBoonForceLegendary,
            enabled: enabled,
            onChange: model.setBoonForceLegendary
        )
        .help(help)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityIdentifier("hades.feature.forceLegendary")
    }

    private func forceDuo(enabled: Bool, help: String) -> some View {
        TrainerCheckboxControl(
            title: text("hades.rarity.forceDuo"),
            isOn: model.settings.effectiveBoonForceDuo,
            enabled: enabled,
            onChange: model.setBoonForceDuo
        )
        .help(help)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityIdentifier("hades.feature.forceDuo")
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
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    forceLegendary(enabled: forceReason == nil, help: forceHelp)
                    forceDuo(enabled: forceReason == nil, help: forceHelp)
                }
                VStack(alignment: .leading, spacing: 4) {
                    forceLegendary(enabled: forceReason == nil, help: forceHelp)
                    forceDuo(enabled: forceReason == nil, help: forceHelp)
                }
            }
            Picker(text("hades.minimumRarity"), selection: Binding(
                get: { model.settings.effectiveBoonRarityTarget },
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
                isOn: model.settings.isEnabled(.boonRarityEnabled),
                enabled: controlState.isInteractive,
                helpText: controlState.helpText,
                tint: controlState.indicatorColor,
                onChange: { model.setFeature(.boonRarityEnabled, value: $0) }
            )
        }
        .trainerGroupedRows()
    }
}
