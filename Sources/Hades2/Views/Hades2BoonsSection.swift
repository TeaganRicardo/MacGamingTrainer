import SwiftUI
import TrainerCore

struct Hades2BoonsSection: View {
    let model: Hades2TrainerModel
    @EnvironmentObject private var localization: TrainerLocalizationStore

    var body: some View {
        TrainerSection(title: localization.string("hades2.section.boonsAndEffects"), icon: Hades2WorkbenchSection.boons.icon) {
            Hades2BoonRarityPanel(model: model)
            Hades2CurrentRunEffectsPanel(model: model)
            Hades2BoonAcquisitionPanel(model: model)
            Hades2ElementsPanel(model: model)
        }
        .trainerSectionTarget(Hades2WorkbenchSection.boons.id)
    }
}
