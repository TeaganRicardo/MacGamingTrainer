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
              let value = TrainerCountField.integer(uses.text, bounds: 0...1000) else { return false }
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
                        accessibilityIdentifier: "hades.remainingUses",
                        width: theme.inlineFieldWidth,
                        enabled: model.canMutate && trait.canSetUses == true,
                        onEditingChanged: { active in
                            if active { uses.begin(target: model.target) } else { uses.end() }
                        },
                        onCommit: { completed in
                            guard completed.changed else { return completed.text }
                            guard let value = TrainerCountField.integer(completed.text, bounds: 0...1000) else {
                                let token = TrainerCountField.rejection(0...1000)
                                model.presentFeedback(token, tone: .warning)
                                return completed.rejected(message: localization.string(token))
                            }
                            return String(value)
                        }
                    )

                    .environment(\.trainerUnavailableFieldHelp, unavailableHelp)
                    TrainerSecondaryActionButton(
                        title: text("hades.apply"),
                        enabled: canApplyUses,
                        widthRole: .compactRow,
                        helpText: unavailableHelp
                    ) {
                        guard let value = TrainerCountField.integer(uses.text, bounds: 0...1000) else {
                            model.presentFeedback(TrainerCountField.rejection(0...1000), tone: .warning)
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
                    helpText: unavailableHelp
                ) {
                    model.refreshTrait(trait)
                }
            }

            if trait.canExpire == true {
                TrainerSecondaryActionButton(
                    title: text(trait.blessing == nil ? "hades.expireEffect" : "hades.activateBlessing"),
                    enabled: model.canMutate && trait.canRemove,
                    widthRole: .compactRow,
                    helpText: unavailableHelp
                ) {
                    model.expireTrait(trait)
                }
            }

            Spacer(minLength: 0)
        }
    }
}

