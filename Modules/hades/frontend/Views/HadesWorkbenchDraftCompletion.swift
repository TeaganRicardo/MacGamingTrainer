import SwiftUI
import TrainerCore

extension HadesModel {
    /// Keep restoration in the same generation-bound edit path as typed input.
    func workbenchMultiplierReset(
        _ feature: HadesFeature, editing: Bool, localization: TrainerLocalizationStore
    ) -> (label: String, enabled: Bool, action: () -> Void)? {
        guard let original = HadesWorkbenchPercent.originalText(for: feature.rawValue) else { return nil }
        let generation = profileDraftGeneration
        let label = localization.string("hades.percent.restoreOriginal", arguments: [
            feature.cheatDefinition.label.resolve(using: localization),
        ])
        let enabled = !editing && canEditIntent && !blocksFollowingAction
            && settings.number(feature) != HadesWorkbenchPercent.originalFactor
        return (label, enabled, {
            guard !editing, self.canEditIntent, !self.blocksFollowingAction,
                  self.settings.number(feature) != HadesWorkbenchPercent.originalFactor else { return }
            _ = self.completeTextEdit(.feature(feature), text: original, changed: true, target: nil,
                                      profileDraftGeneration: generation) { _ in }
        })
    }
    /// Hero-owned value edits retain the Hero observed when editing began.
    /// Permanent resource edits commit against the loaded save. Both kinds of
    /// live draft expire when the runtime retires those owners, even at the same PID.
    func workbenchCompletion(_ edit: HadesTextEdit, localization: TrainerLocalizationStore) -> (TrainerTextField.Completion) -> String {
        let target = self.target
        let generation = runtimeOwnerGeneration
        let profileGeneration = profileDraftGeneration
        return { draft in
            self.completeTextEdit(edit, text: draft.text, changed: draft.changed, target: target,
                                   runtimeOwnerGeneration: generation,
                                   profileDraftGeneration: profileGeneration) { token in
                _ = draft.rejected(message: localization.string(token))
            }
        }
    }
}
