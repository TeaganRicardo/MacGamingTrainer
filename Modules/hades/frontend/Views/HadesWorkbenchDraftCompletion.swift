import SwiftUI
import TrainerCore

extension HadesTrainerModel {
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
