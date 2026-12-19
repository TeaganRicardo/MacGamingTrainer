import Foundation
import Observation
import TrainerCore

@MainActor
@Observable
final class DeadCellsEquipment {
    var equipmentSearch = ""
    var selectedEquipmentSlot: DeadCellsEquipmentSlot?
    private var officialItemDescriptions: [String: [String: String]]?
    @ObservationIgnored private var descriptionReadLifecycle: UUID?

    func loadOfficialItemDescriptionsIfMissing(using backendSession: TrainerBackendSession) {
        let lifecycle = backendSession.lifecycleID
        guard officialItemDescriptions == nil, descriptionReadLifecycle != lifecycle else { return }
        descriptionReadLifecycle = lifecycle
        backendSession.send(DeadCellsCommand.itemDescriptionCatalog, connected: false,
                            operation: "deadcells.op.itemDescriptions", announceSuccess: false,
                            reply: { [weak self, weak backendSession] reply in
            guard let self, backendSession?.lifecycleID == lifecycle, reply.success,
                  let descriptions = reply.result?["itemDescriptions"] as? [String: [String: String]],
                  !descriptions.isEmpty else { return }
            self.officialItemDescriptions = descriptions
        }, completion: { [weak self] _ in
            if self?.descriptionReadLifecycle == lifecycle { self?.descriptionReadLifecycle = nil }
        })
    }

    func officialItemDescription(_ itemID: String, language: TrainerPresentationLanguage) -> String? {
        officialItemDescriptions?[itemID]?[language.rawValue]
    }
}
