import SwiftUI

/// Product-level presentation states for every visual popup selector.
/// Runtime/data reasons may change interaction, but they collapse into exactly
/// these two states. Each state is the native macOS popup presentation for that
/// state (enabled or disabled); Core never repaints the control.
package enum TrainerPickerPresentationState: Equatable {
    case interactive
    case unavailable

    fileprivate var allowsInteraction: Bool { self == .interactive }
}

/// Shared owner for geometry and availability of an in-window Picker.
///
/// The native popup owns its bezel, title, indicator, menu, keyboard behavior
/// and accessibility. On macOS 26 and later SwiftUI draws it itself, with no
/// `NSPopUpButton` in the view tree, so it cannot be restyled by repainting
/// around it or by patching AppKit views. The dark appearance is declared once
/// on `NSApp` (see `AppDelegate`), so SwiftUI `Picker`s and AppKit
/// `TrainerNestedPopupButton`s share the same neutral dark chrome without
/// over-tinting the popup bezel or label text.
private struct TrainerPickerPresentationModifier: ViewModifier {
    let role: TrainerPickerWidthRole
    let state: TrainerPickerPresentationState

    func body(content: Content) -> some View {
        content
            .pickerStyle(.menu)
            .trainerPickerWidth(role)
            .disabled(!state.allowsInteraction)
    }
}

extension View {
    /// Shared Picker owner. Width is geometry only; availability selects the
    /// native enabled or disabled popup, never a repainted variant.
    package func trainerPicker(
        _ role: TrainerPickerWidthRole = .rowValue,
        state: TrainerPickerPresentationState = .interactive
    ) -> some View {
        modifier(TrainerPickerPresentationModifier(role: role, state: state))
    }
}
