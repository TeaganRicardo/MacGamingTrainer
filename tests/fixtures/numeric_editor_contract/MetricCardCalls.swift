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

    _ = TrainerStatMetricCard(title: "", icon: definition.icon, text: draft, focus: focus, focusValue: 0,
                              unit: .percent(field), supported: true, available: true, editable: true, accessory: lock, resetAction: reset)
    _ = TrainerStatMetricCard(title: "", icon: definition.icon, text: draft, focus: focus, focusValue: 0,
                              unit: .percent(field), supported: true, available: true, editable: true) // expected-error {{missing argument for parameter 'accessory' in call}}
    _ = TrainerStatMetricCard(title: "", icon: definition.icon, text: draft, focus: focus, focusValue: 0,
                              unit: .percent(field), supported: true, available: true, editable: true, accessory: lock, suffix: "×") // expected-error {{extra argument 'suffix' in call}}
    _ = TrainerStatMetricCard(title: "", icon: definition.icon, text: draft, focus: focus, focusValue: 0,
                              unit: .percent(field), supported: true, available: true, editable: true, accessory: lock, reset: ("Reset", true, {})) // expected-error {{extra argument 'reset' in call}}
}

// The caller must supply the numeric contract, including qualified calls.
// Import the shipping module normally so internal initializers stay hidden.
@MainActor
func editorContracts(_ draft: Binding<String>, percent: TrainerPercentField) {
    _ = #/TrainerNumberField(text: archived)/#
    _ = #/"/#
    _ = TrainerNumberField(numeric: .count(basis: "owned items"), text: draft)
    _ = TrainerCore.TrainerNumberField.init(numeric: .percent(percent), text: draft)
    _ = TrainerNumberField(text: draft) // expected-error {{missing argument for parameter 'numeric' in call}}
    _ = TrainerCore.TrainerNumberField.init(text: draft) // expected-error {{missing argument for parameter 'numeric' in call}}
}
