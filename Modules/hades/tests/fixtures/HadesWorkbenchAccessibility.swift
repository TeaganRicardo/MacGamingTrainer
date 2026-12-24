import AppKit
import SwiftUI
@testable import Hades
@testable import TrainerCore

@main struct HadesWorkbenchAccessibility {
    @MainActor static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        enableNativeAccessibility()
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        let session = TrainerBackendSession(client: BackendClient(process: BackendProcess(executableURL: URL(fileURLWithPath: "/usr/bin/false"))))
        let model = makeFixtureModel(HadesGameModule.self, session: session,
            logSink: TrainerLogSink(url: folder.appendingPathComponent("trainer.log"))) {
            HadesModel(services: $0, defaults: InMemoryDefaults(), runLogDirectoryURL: folder.appendingPathComponent("no-game"))
        }
        let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
        localization.registerModulePresentation(prefix: HadesGameModule.presentationKeyPrefix) {
            HadesGameModule.presentationText(key: $0, arguments: $1, language: $2)
        }
        let host = NSHostingView(rootView: AnyView(EmptyView()))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 2200),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        func text(_ key: String) -> String { localization.string(key) }
        func label(_ keys: String...) -> String { keys.map(text).joined(separator: ", ") }
        func verify<V: View>(_ view: V, _ expected: [String]) {
            host.rootView = AnyView(view.frame(width: 960).environmentObject(localization).trainerTheme(.standard))
            let deadline = Date().addingTimeInterval(8)
            var actual: Set<String> = []
            repeat {
                host.layoutSubtreeIfNeeded()
                actual = Set(nativeAccessibilityControls(host).filter { $0.role == "AXButton" }.compactMap(\.label))
                if Set(expected).isSubset(of: actual) { return }
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            } while Date() < deadline
            fatalError("Missing target-aware buttons in \(localization.language): \(Set(expected).subtracting(actual)); actual: \(actual.sorted())")
        }
        for language in [TrainerPresentationLanguage.en, .zhCN] {
            localization.language = language
            model.rooms.apply(nil)
            verify(HadesRoomsPanel(model: model), [
                label("hades.worldActions.modifyExit", "hades.apply"),
                label("hades.occurrence.title", "hades.apply"),
            ])
            verify(HadesGatheringPanel(model: model), [text("hades.gainResource")])
            verify(HadesBoonsSection(model: model), [
                label("hades.purgingPool", "hades.open"),
                label("hades.chaosBlessing", "hades.chaosCurse", "hades.acquire"),
                label("hades.catalog", "hades.acquire"),
                label("hades.currentTraits", "hades.setLevel"),
                label("hades.currentTraits", "hades.setRarity"),
                label("hades.currentTraits", "hades.remove"),
            ])
            let trait = HadesCurrentTrait(instanceId: "fixture", name: "FixtureUnknownTrait", rarity: "Common", level: 1,
                canEdit: false, canRemove: true, limitation: "", remainingUses: 2, canSetUses: true,
                canExpire: true, canRefresh: true)
            let traitName = model.workbenchDisplay.traitName(trait.name, catalog: model.boons.catalog, language: language)
            verify(HadesEffectLifecycleControls(model: model, trait: trait), [
                label("hades.remainingUses", "hades.apply"),
                traitName + ", " + text("hades.refreshEffect"),
                traitName + ", " + text("hades.expireEffect"),
            ])
            // Observe active leases, not a button press: never launch a Worker or mutate a game.
            model.rooms.apply(HadesWorldObservation(roomId: "fixture", doors: [
                HadesWorldDoor(id: "door", doorToken: "door", number: 1, roomName: "room", roomKind: "combat",
                    reward: "Money", rewardWarning: nil, targets: [],
                    activeLease: HadesWorldActionLease(room: "room", reward: "Money", leaseToken: "lease"))
            ], canFish: false, fishingReason: nil, canChaos: false, chaosReason: nil, objects: [], objectReasons: nil,
                occurrenceTargets: [], occurrence: HadesWorldOccurrenceLease(target: "story", leaseToken: "next")))
            verify(HadesRoomsPanel(model: model), [
                label("hades.worldActions.modifyExit", "hades.worldActions.undo"),
                label("hades.occurrence.title", "hades.cancel"),
            ])
        }
        print("hades_workbench_accessibility_ok")
    }
}
