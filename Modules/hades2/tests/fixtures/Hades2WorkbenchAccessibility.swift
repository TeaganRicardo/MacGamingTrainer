import AppKit
import SwiftUI
@testable import Hades2
@testable import TrainerCore

@main struct Hades2WorkbenchAccessibility {
    @MainActor static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        enableNativeAccessibility()
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        let session = TrainerBackendSession(client: BackendClient(process: BackendProcess(executableURL: URL(fileURLWithPath: "/usr/bin/false"))))
        let model = makeFixtureModel(Hades2GameModule.self, session: session,
            logSink: TrainerLogSink(url: folder.appendingPathComponent("trainer.log"))) {
            Hades2TrainerModel(services: $0, runLogDirectoryURL: folder.appendingPathComponent("no-game"), shortcutDefaults: InMemoryDefaults())
        }
        let localization = TrainerLocalizationStore(defaults: InMemoryDefaults())
        localization.registerModulePresentation(prefix: Hades2GameModule.presentationKeyPrefix) {
            Hades2GameModule.presentationText(key: $0, arguments: $1, language: $2)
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
            model.rooms.applyObservation(Hades2StatePatch(["worldActions": ["exits": []]]))
            model.traits.currentRunTraits = []
            verify(Hades2RoomsSection(model: model), [
                label("hades2.worldActions.modifyExit", "hades2.worldActions.apply"),
                label("hades2.occurrence.title", "hades2.worldActions.apply"),
            ])
            verify(Hades2BoonsSection(model: model), [
                label("hades2.spawn.purgingPool", "hades2.spawn.open"),
                label("hades2.spawn.chaosBlessing", "hades2.spawn.chaosCurse", "hades2.spawn.acquire"),
                label("hades2.spawn.exactBoons", "hades2.spawn.acquire"),
                label("hades2.traits.manager", "hades2.traits.applyLevel"),
                label("hades2.traits.manager", "hades2.traits.applyRarity"),
                label("hades2.traits.manager", "hades2.traits.remove"),
            ])
            verify(Hades2ResourcesSection(model: model), [label("hades2.garden.title", "hades2.garden.matureNow")])
            model.traits.applyObservation(Hades2StatePatch(["currentRunTraits": [[
                "generationId": "fixture", "runId": "fixture", "instanceId": "fixture", "name": "FixtureTrait",
                "displayName": "测试效果", "englishName": "Test Effect", "family": "temporary", "remainingUses": 2,
                "canSetRemainingUses": true, "canExpire": true, "level": 1, "rarity": "Common"
            ]]]))
            let target = language == .en ? "Test Effect" : "测试效果"
            verify(Hades2CurrentRunEffectsPanel(model: model), [
                label("hades2.traits.remainingUses", "hades2.traits.apply"),
                target + ", " + text("hades2.traits.expireNow"),
                target + ", " + text("hades2.traits.applyLevel"),
                target + ", " + text("hades2.traits.applyRarity"),
            ])
            model.rooms.applyObservation(Hades2StatePatch(["worldActions": [
                "exits": [["doorToken": "door", "objectId": 1, "ordinal": 1, "roomName": "room", "reward": "Money", "targets": [],
                    "activeLease": ["room": "room", "reward": "Money", "leaseToken": "lease"]]],
                "occurrence": ["target": "story", "leaseToken": "next"]
            ]]))
            verify(Hades2RoomsSection(model: model), [
                label("hades2.worldActions.modifyExit", "hades2.worldActions.undo"),
                label("hades2.occurrence.title", "hades2.worldActions.cancel"),
            ])
        }
        print("hades2_workbench_accessibility_ok")
    }
}
