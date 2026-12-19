import Foundation
import SwiftUI
import TrainerCore

enum Hades2DraftText {
    static func compactNumber(_ value: Double) -> String {
        guard value.isFinite else { return "" }
        let rounded = (value * 100).rounded() / 100
        let normalized = rounded == 0 ? 0 : rounded
        if normalized == normalized.rounded() { return String(format: "%.0f", normalized) }
        var formatted = String(format: "%.2f", normalized)
        while formatted.last == "0" { formatted.removeLast() }
        if formatted.last == "." { formatted.removeLast() }
        return formatted
    }

    static func number(_ value: Double?) -> String {
        value.map { String(format: "%.0f", $0) } ?? "—"
    }
}

extension Hades2TrainerModel {
    func textCompletion(
        _ edit: Hades2RuntimeTextEdit, localization: TrainerLocalizationStore
    ) -> (TrainerTextField.Completion) -> String {
        let generation = editGeneration
        return { draft in
            self.completeTextEdit(edit, text: draft.text, changed: draft.changed, generation: generation)
            { token in _ = draft.rejected(message: localization.string(token)) }
        }
    }
}

struct Hades2DraftGeneration: ViewModifier {
    let model: Hades2TrainerModel

    func body(content: Content) -> some View {
        content.environment(\.trainerDraftGeneration, model.editGeneration)
    }
}
