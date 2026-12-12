import SwiftUI
import TrainerCore

struct Hades2BoonsSection: View {
    let model: Hades2TrainerModel
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        TrainerSection(title: localization.string("hades2.section.boonsAndEffects"), icon: Hades2WorkbenchSection.boons.icon) {
            Hades2BoonRarityPanel(model: model)
            Hades2CurrentRunEffectsPanel(model: model)
            Hades2BoonAcquisitionPanel(model: model)
            Hades2PurgingPoolRow(model: model)
            Hades2ElementsPanel(model: model)
        }
        .trainerSectionTarget(Hades2WorkbenchSection.boons.id)
    }
}

private struct Hades2PurgingPoolRow: View {
    let model: Hades2TrainerModel
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        let definition = Hades2CheatCatalog.definition(id: "openSellTraits")!
        return TrainerCheatOneShotRow(
            definition: definition,
            tint: model.canOpenSellTraits ? theme.accent : theme.inactive,
            emphasized: model.canOpenSellTraits
        ) {
            TrainerShortcutBadgeSlot(text: definition.shortcutID.flatMap(ShortcutAction.init(rawValue:)).flatMap(model.shortcutText))
        } actionButton: {
            TrainerSecondaryActionButton(
                title: localization.string("hades2.spawn.open"),
                enabled: model.canOpenSellTraits,
                widthRole: .compactRow,
                helpText: model.openSellTraitsUnavailable.map { localization.string($0) }
            ) { _ = model.openSellTraits() }
        }
        .trainerGroupedRows()
    }
}
