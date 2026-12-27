import SwiftUI
import TrainerCore

@MainActor
func metricUnits(_ draft: Binding<String>, focus: Binding<Int?>, field: TrainerPercentField,
                 definition: TrainerCheatDefinition) {
    let lock = TrainerMetricAccessory.lock(locked: false, enabled: true) {}
    let reset = TrainerMetricResetAction(label: "Reset", enabled: true) {}

    _ = TrainerStatMetricCard(title: "", icon: definition.icon, text: draft, focus: focus, focusValue: 0,
                              unit: .count, supported: true, available: true, editable: true, accessory: lock)
    _ = TrainerStatMetricCard(title: "", icon: definition.icon, text: draft, focus: focus, focusValue: 0,
                              unit: .percent(field), supported: true, available: true, editable: true,
                              accessory: .readOnly(), resetAction: reset)
    _ = TrainerStatMetricCard(title: "", icon: definition.icon, text: draft, focus: focus, focusValue: 0,
                              unit: .count, supported: true, available: true, editable: true) // expected-error {{missing argument for parameter 'accessory' in call}}
    _ = TrainerStatMetricCard(title: "", icon: definition.icon, text: draft, focus: focus, focusValue: 0,
                              unit: "×", supported: true, available: true, editable: true, accessory: lock) // expected-error {{cannot convert value of type 'String' to expected argument type 'TrainerStatMetricUnit'}}
    _ = TrainerStatMetricCard(title: "", icon: definition.icon, text: draft, focus: focus, focusValue: 0,
                              suffix: "×", supported: true, available: true, editable: true, accessory: lock) // expected-error {{extra argument 'suffix' in call}} expected-error {{missing argument for parameter 'unit' in call}}

    _ = TrainerCheatMultiplierCard(definition: definition, text: draft, focus: focus, focusValue: 0,
                                   field: field, editable: true, accessory: lock, resetAction: reset)
    _ = TrainerCheatMultiplierCard(definition: definition, text: draft, focus: focus, focusValue: 0,
                                   field: field, editable: true) // expected-error {{missing argument for parameter 'accessory' in call}}
    _ = TrainerCheatMultiplierCard(definition: definition, text: draft, focus: focus, focusValue: 0,
                                   field: field, editable: true, accessory: lock, suffix: "×") // expected-error {{extra argument 'suffix' in call}}
    _ = TrainerCheatMultiplierCard(definition: definition, text: draft, focus: focus, focusValue: 0,
                                   field: field, editable: true, accessory: lock, reset: ("Reset", true, {})) // expected-error {{extra argument 'reset' in call}}
}
