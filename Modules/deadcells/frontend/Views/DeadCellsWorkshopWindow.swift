import SwiftUI

struct DeadCellsWorkshopWindow: View {
    let model: DeadCellsModel

    var body: some View {
        DeadCellsWorkshopExportView(
            backendReady: model.hostActionsEnabled,
            isBusy: model.workshopExportBusy,
            receipt: model.workshopExportReceipt,
            failure: model.workshopExportFailure,
            onExport: { model.exportWorkshop(source: $0, destination: $1, health: $2) }
        )
    }
}
