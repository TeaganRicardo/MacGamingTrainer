import SwiftUI
import TrainerCore

struct HadesEffectLifecycleControls: View {
    let model: HadesModel
    let trait: HadesCurrentTrait
    @EnvironmentObject private var localization: TrainerLocalizationStore
    @Environment(\.trainerTheme) private var theme
    @State private var uses = HadesNumberDraft(value: 0)

    private func text(_ key: String) -> String { localization.string(key) }

    private var canApplyUses: Bool {
        guard model.canMutate, trait.canSetUses == true,
              let remaining = trait.remainingUses,
              let value = Int(uses.text), (0...1000).contains(value) else { return false }
        return value != remaining
    }

    var body: some View {
        let unavailableHelp = model.liveEditUnavailableReason.map { localization.string($0) }
        HStack(spacing: TrainerManagedRowLayout.rowSpacing) {
            if let remaining = trait.remainingUses {
                HStack(spacing: TrainerTheme.inlinePairSpacing) {
                    Text(text("hades.remainingUses"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    TrainerNumberField(
                        numeric: .count(basis: "remaining boon uses"),
                        text: Binding(get: { uses.text }, set: { uses.update($0) }),
                        accessibilityLabel: text("hades.remainingUses"),
                        width: theme.inlineFieldWidth,
                        enabled: model.canMutate && trait.canSetUses == true,
                        onEditingChanged: { active in
                            if active { uses.begin(target: model.target) } else { uses.end() }
                        },
                        onCommit: { completed in
                            guard completed.changed else { return completed.text }
                            guard let value = Int(completed.text), (0...1000).contains(value) else {
                                model.rejectInvalidValue()
                                return completed.rejected(message: text("hades.error.invalidValue"))
                            }
                            return String(value)
                        }
                    )

                    .environment(\.trainerUnavailableFieldHelp, unavailableHelp)
                    TrainerSecondaryActionButton(
                        title: text("hades.apply"),
                        enabled: canApplyUses,
                        widthRole: .compactRow,
                        helpText: unavailableHelp,
                        accessibilityLabel: text("hades.remainingUses") + ", " + text("hades.apply")
                    ) {
                        guard let value = Int(uses.text), (0...1000).contains(value) else {
                            model.rejectInvalidValue()
                            return
                        }
                        model.setTraitUses(trait, uses: value, target: uses.target ?? model.target)
                    }
                    .onChange(of: remaining, initial: true) { _, value in
                        uses.observe(Double(value))
                    }
                }
            }

            if trait.canRefresh == true {
                TrainerSecondaryActionButton(
                    title: text("hades.refreshEffect"),
                    enabled: model.canMutate,
                    widthRole: .compactRow,
                    helpText: unavailableHelp,
                    accessibilityLabel: model.workbenchDisplay.traitName(trait.name, catalog: model.boons.catalog, language: localization.language)
                        + ", " + text("hades.refreshEffect")
                ) {
                    model.refreshTrait(trait)
                }
            }

            if trait.canExpire == true {
                TrainerSecondaryActionButton(
                    title: text(trait.blessing == nil ? "hades.expireEffect" : "hades.activateBlessing"),
                    enabled: model.canMutate && trait.canRemove,
                    widthRole: .compactRow,
                    helpText: unavailableHelp,
                    accessibilityLabel: model.workbenchDisplay.traitName(trait.name, catalog: model.boons.catalog, language: localization.language)
                        + ", " + text(trait.blessing == nil ? "hades.expireEffect" : "hades.activateBlessing")
                ) {
                    model.expireTrait(trait)
                }
            }

            Spacer(minLength: 0)
        }
    }
}

