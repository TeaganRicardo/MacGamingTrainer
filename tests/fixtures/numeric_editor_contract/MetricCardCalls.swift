import SwiftUI
import TrainerCore

@MainActor
func metricUnits(_ draft: Binding<String>, focus: Binding<Int?>, field: TrainerPercentField,
                 definition: TrainerCheatDefinition) {
    _ = TrainerStatMetricCard(title: "", icon: definition.icon, text: draft, focus: focus, focusValue: 0,
                              unit: .count, supported: true, available: true, editable: true)
    _ = TrainerStatMetricCard(title: "", icon: definition.icon, text: draft, focus: focus, focusValue: 0,
                              unit: .percent(field), supported: true, available: true, editable: true)
    _ = TrainerStatMetricCard(title: "", icon: definition.icon, text: draft, focus: focus, focusValue: 0,
                              unit: "×", supported: true, available: true, editable: true) // expected-error {{cannot convert value of type 'String' to expected argument type 'TrainerStatMetricUnit'}}
    _ = TrainerStatMetricCard(title: "", icon: definition.icon, text: draft, focus: focus, focusValue: 0,
                              suffix: "×", supported: true, available: true, editable: true) // expected-error {{extra argument 'suffix' in call}} expected-error {{missing argument for parameter 'unit' in call}}
    _ = TrainerCheatMultiplierCard(definition: definition, text: draft, focus: focus, focusValue: 0,
                                   field: field, editable: true)
    _ = TrainerCheatMultiplierCard(definition: definition, text: draft, focus: focus, focusValue: 0,
                                   field: field, editable: true, suffix: "×") // expected-error {{extra argument 'suffix' in call}}
}
