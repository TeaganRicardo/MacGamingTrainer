import SwiftUI
import TrainerCore

struct HadesTrainerView: View {
    @Bindable var model: HadesTrainerModel
    @Environment(\.trainerTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.pageSpacing) {
            HadesValuesSection(model: model)
            HadesCommonControlsSection(model: model)
            HadesBoonsSection(model: model)
            HadesResourcesSection(model: model)
            HadesRoomsPanel(model: model).trainerSectionTarget(HadesWorkbenchSection.rooms.id)
            HadesManagementSection()
        }
        .sheet(isPresented: $model.shortcutSettingsPresented) { HadesShortcutSettingsView(model: model) }
        .sheet(isPresented: $model.profilesPresented) { HadesProfileManagerView(model: model) }
        .sheet(isPresented: $model.diagnosticsPresented) { HadesDiagnosticsView(model: model) }
        .background {
            TrainerGamePageVisibilityObserver { visible in
                if !visible {
                    if model.shortcutSettingsPresented { model.shortcutSettingsPresented = false }
                    if model.profilesPresented { model.profilesPresented = false }
                    if model.diagnosticsPresented { model.diagnosticsPresented = false }
                }
            }
        }
    }
}

/// Keep native input and accessibility disabled immediately. A quick toggle
/// settles before unrelated controls start fading; a slow write still dims.
struct HadesActionDimming: ViewModifier {
    let model: HadesTrainerModel
    let enabled: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let delay = !enabled && model.defersActionDimming
        content.animation(delay ? TrainerMotion.animation(.transientFeedback, reduceMotion: reduceMotion)?.delay(0.12) : nil,
                          value: enabled)
    }
}
