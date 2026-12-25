import Foundation

/// Game packs in the player's own Modules folder, outside the App.
@MainActor
package enum TrainerInstalledPacks {
    static var directory: URL { BackendDataLayout.root().appendingPathComponent("Modules", isDirectory: true) }

    /// Add every usable pack. A pack that cannot be used leaves the App and the
    /// other games alone; the log says why.
    package static func open(
        in application: TrainerApplicationCoordinator, from directory: URL? = nil,
        log: (String) -> Void = { NSLog("%@", $0) }
    ) {
        let root = directory ?? self.directory
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        for name in names.sorted() where !name.hasPrefix(".") {
            let location = root.appendingPathComponent(name, isDirectory: true)
            guard GamePackValidator.nodeKind(atPath: location.path) == .directory else { continue }
            do {
                let pack = try TrainerGamePack(verifying: location)
                if let refusal = application.addGame(TrainerModuleVersion(pack)) {
                    log("Game pack \(name) refused: \(pack.location.moduleID) \(pack.version), \(refusal).")
                } else {
                    log("Game pack \(name) opened: \(pack.location.moduleID) \(pack.version).")
                }
            } catch {
                log("Game pack \(name) refused: \(error)")
            }
        }
    }
}
