import Foundation
import Observation
import TrainerCore

@MainActor
@Observable
final class Hades2Materials {
    var activeStatusRequestID: UUID?
    var resources: [MaterialResource] = []
    let display = Hades2MaterialDisplayCatalog()

    func retire() {
        resources = []
        display.retireObservation()
    }

    func apply(_ patch: Hades2StatePatch, connected: Bool) {
        if let observed = patch.resources {
            resources = observed
            display.observeRows(observed, connected: connected)
        }
    }
}

extension Hades2TrainerModel {
    func setResource(_ resource: String, amount: String) {
        guard resource == "Money" ? canSetResource : canUseMaterialEditor,
              let count = amountValue(amount) else { return }
        let current: Double?
        if resource == "Money" { current = values.money }
        else { current = materials.resources.first(where: { $0.id == resource })?.count }
        guard resource == "Money" || materials.resources.contains(where: { $0.id == resource }) else { return }
        if let current = current, Int(current.rounded()) == count { return }
        sendEdit(request: .setResource(resource: resource, amount: count), title: "hades2.op.updateResource")
    }

    func lockResource(_ resource: String, locked: Bool) {
        guard resource == "Money" ? canSetResource && !(locked && settings.infiniteMoney) : canUseMaterialEditor else { return }
        guard resource == "Money" || materials.resources.contains(where: { $0.id == resource }) else { return }
        let request = Hades2Request.lockResource(resource: resource, locked: locked)
        let title = locked ? "hades2.op.lockResource" : "hades2.op.unlockResource"
        if resource == "Money" {
            sendMetricLock(request, .money, selecting: locked, title: title)
        } else {
            send(request, title: title)
        }
    }
}
