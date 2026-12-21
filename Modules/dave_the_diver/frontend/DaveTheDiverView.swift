import SwiftUI
import TrainerCore

struct DaveTheDiverView: View {
    @Environment(\.trainerTheme) private var theme
    @EnvironmentObject private var localization: TrainerLocalizationStore
    let model: DaveTheDiverModel

    var body: some View {
        let prepare = model.confirmSetup == .prepare
        let title = localization.string(prepare ? "daveTheDiver.manage.prepare" : "daveTheDiver.manage.restore")
        VStack(alignment: .leading, spacing: theme.pageSpacing) {
            DaveTheDiverValuesSection(model: model)
            DaveTheDiverCommonSection(model: model)
            DaveTheDiverToggleSection(model: model, section: DaveTheDiverGameModule.fishing,
                                     toggles: DaveTheDiverCheats.fishingToggles)
            DaveTheDiverToggleSection(model: model, section: DaveTheDiverGameModule.restaurant,
                                     toggles: DaveTheDiverCheats.restaurantToggles)
            DaveTheDiverSlice3Section(model: model)
            DaveTheDiverItemsSection(model: model)
            DaveTheDiverManagement()
        }
        .sheet(isPresented: Bindable(model).showShortcuts) {
            DaveTheDiverShortcutSettings(model: model)
        }
        .sheet(isPresented: Bindable(model).showDiagnostics) {
            DaveTheDiverDiagnostics(model: model)
        }
        .alert(title, isPresented: Binding(
            get: { model.confirmSetup != nil },
            set: { if !$0 { model.confirmSetup = nil } }
        ), presenting: model.confirmSetup) { command in
            Button(title) { model.changeSetup(command) }
            Button(localization.string("host.cancel"), role: .cancel) {}
        } message: { _ in
            Text(localization.string(prepare ? "daveTheDiver.manage.prepareHelp" : "daveTheDiver.manage.restoreHelp"))
        }
    }
}
