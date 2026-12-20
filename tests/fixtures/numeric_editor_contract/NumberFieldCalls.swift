import SwiftUI
import TrainerCore

func editorContracts(_ draft: Binding<String>, percent: TrainerPercentField) {
    _ = #/TrainerNumberField(text: archived)/#
    _ = #/"/#

    #if OMIT_DIRECT_DECLARATION
    _ = TrainerNumberField(text: draft)
    #else
    _ = TrainerNumberField(numeric: .count(basis: "owned items"), text: draft)
    #endif

    #if OMIT_QUALIFIED_DECLARATION
    _ = TrainerCore.TrainerNumberField.init(text: draft)
    #else
    _ = TrainerCore.TrainerNumberField.init(numeric: .percent(percent), text: draft)
    #endif
}
