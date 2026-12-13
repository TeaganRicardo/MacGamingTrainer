import Foundation
import SwiftUI
import TrainerCore

/// Common Controls: the catalog's toggles in visible order, which is also the
/// order of their default hotkeys.
struct ReferenceFixtureCommonControlsSection: View {
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    let model: ReferenceFixtureModel

    var body: some View {
        let section = ReferenceFixtureWorkbenchSection.common
        let toggles = ReferenceFixtureCheats.catalog.definitions(ofKind: .toggle)
        TrainerSection(title: localization.string(section.titleKey), icon: section.item.icon) {
            VStack(spacing: 1) {
                ForEach(toggles) { cheat in
                    TrainerCheatToggleRow(
                        definition: cheat,
                        state: model.featurePresentation(cheat)
                            .trainerControlState(using: theme, localization: localization),
                        shortcutText: shortcut(cheat)
                    ) {
                        model.toggle(cheat)
                    }
                }
                goldPresets
            }
            .trainerShortcutBadgeLane(toggles.map(shortcut))
            .trainerGroupedRows()
        }
        .trainerSectionTarget(section.id)
    }

    private func shortcut(_ cheat: TrainerCheatDefinition) -> String? {
        cheat.shortcutID.flatMap(ReferenceFixtureShortcutAction.init(rawValue:)).map(model.shortcutText)
    }

    private var goldPresets: some View {
        let generation = model.editGeneration
        let title = localization.string("referenceFixture.feature.goldPreset")
        let reason = model.goldUnavailableReason
        let initial = ReferenceFixtureCommand.Gold.defaultValue
        let amounts = [initial] + [100, 500].filter { $0 != initial && ReferenceFixtureCommand.Gold.bounds.contains($0) }
        return TrainerLabeledControlRow(
            title: title, icon: ReferenceFixtureCheats.gold.icon,
            tint: reason == nil ? theme.accent : theme.inactive, emphasized: false,
            helpText: reason.map { localization.string($0) } ?? ""
        ) {
            TrainerShortcutBadgeSlot(text: nil)
            TrainerNestedPopupButton(
                title: TrainerPopupLabel(primary: model.gold.map(String.init) ?? "—"),
                entries: amounts.map { amount in
                    let current = model.gold == amount
                    let suffix = current ? [" · " + localization.string("referenceFixture.feature.current")] : []
                    return .item(id: String(amount), label: TrainerPopupLabel(primary: String(amount), mutedSuffixes: suffix),
                                 enabled: reason == nil && !current, selected: current)
                },
                accessibilityLabel: title, accessibilityIdentifier: "referenceFixture.goldPreset"
            ) { id in
                guard let amount = Int(id), amounts.contains(amount) else { return }
                model.setGold(amount, generation: generation)
            }
            .id(generation)
            .trainerPicker(.rowValue, state: reason == nil ? .interactive : .unavailable)
        }
    }
}
