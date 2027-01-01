import SwiftUI

/// One labeled row with two native Pickers in the lane of a single-picker row.
package struct TrainerDualPickerActionRow<FirstPicker: View, SecondPicker: View, Shortcut: View, Action: View>: View {
    @Environment(\.trainerTheme) private var theme
    let title: String
    let icon: TrainerSemanticIcon
    let tint: Color
    let emphasized: Bool
    let helpText: String
    let firstPicker: FirstPicker
    let secondPicker: SecondPicker
    let shortcut: Shortcut
    let action: Action

    package init(title: String, icon: TrainerSemanticIcon, tint: Color, emphasized: Bool,
         helpText: String = "",
         @ViewBuilder firstPicker: () -> FirstPicker,
         @ViewBuilder secondPicker: () -> SecondPicker,
         @ViewBuilder shortcut: () -> Shortcut,
         @ViewBuilder action: () -> Action) {
        self.title = title
        self.icon = icon
        self.tint = tint
        self.emphasized = emphasized
        self.helpText = helpText
        self.firstPicker = firstPicker()
        self.secondPicker = secondPicker()
        self.shortcut = shortcut()
        self.action = action()
    }

    package var body: some View {
        TrainerRow {
            TrainerPickerActionLayout(
                labelWidth: theme.pickerActionLabelWidth,
                minimumPickerWidth: theme.pickerStandardWidth,
                maximumPickerWidth: theme.pickerActionMaxWidth,
                minimumIntermediateWidth: theme.shortcutBadgeMinimumWidth,
                minimumActionWidth: theme.compactActionWidth,
                pickers: 2
            ) {
                TrainerIconLabel(title: title, icon: icon, tint: tint, emphasized: emphasized)
                    .frame(width: theme.pickerActionLabelWidth, alignment: .leading)
                    .help(helpText)
                firstPicker
                secondPicker
                shortcut
                action
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
