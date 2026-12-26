import TrainerCore

typealias DeadCellsWorkshopWindowState = TrainerFileTransformWindowState
typealias DeadCellsWorkshopWindow = TrainerFileTransformWindow

extension TrainerFileTransformWindowState {
    convenience init(model: DeadCellsModel) {
        self.init(tool: .deadCellsWorkshop, backendReady: { model.hostActionsEnabled }) { request, reply, completion in
            let action: DeadCellsRequest = switch request {
            case .catalog(let source): .workshopCatalog(source: source)
            case .preview(let source, let changes): .workshopPreview(source: source, changes: changes)
            case .export(let source, let folder, let changes): .exportWorkshop(source: source, destination: folder, changes: changes)
            }
            model.send(action, operation: "deadcells.workshop.title", announceSuccess: false, reply: reply, completion: completion)
        }
    }
}
