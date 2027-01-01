import Foundation
import Combine
import SwiftUI

@MainActor
struct LocalizationBehaviorTest {
    private static func checkPackConnectionText(_ strings: TrainerLocalizationStore) {
        let pack = StubModule.offlinePack()
        let details: [(String, [String], String, String)] = [
            ("awaitingDetect", [], "等待检测", "Awaiting Detection"),
            ("buildDetail", ["38284"], "构建 38284", "Build 38284"),
            ("buildDetailWithPID", ["38284", "47"], "构建 38284 · PID 47", "Build 38284 · PID 47"),
            ("versionDetail", ["1.2"], "版本 1.2", "Version 1.2"),
            ("versionDetailWithPID", ["1.2", "47"], "版本 1.2 · PID 47", "Version 1.2 · PID 47"),
        ]
        for (name, arguments, chinese, english) in details {
            let key = "host.status.\(name)"
            let report: [String: Any] = [
                "connected": true, "controls": [:],
                "status": ["key": "host.status.running"],
                "detail": ["key": key, "arguments": arguments] as [String: Any],
            ]
            pack.applyBackendPayload(["workbench": report])
            let text = pack.connectionDetailText
            precondition(pack.statusTitle == TrainerTextToken(key: "host.status.running"))
            precondition(text == TrainerTextToken(key: key, arguments: arguments))
            precondition(strings.localized(text.key, language: .zhCN, arguments: text.arguments) == chinese)
            precondition(strings.localized(text.key, language: .en, arguments: text.arguments) == english)
        }
        // Statuses beyond Core's fallbacks are supplied by Packs. Keep
        // checking the shared vocabulary via the same path a Pack uses.
        for name in ["running", "notRunning", "notInstalled", "incompatible", "restartRequired",
                     "backendStopped", "exiting", "operable", "awaitingScene", "mainMenu", "run"] {
            let key = "host.status.\(name)"
            let report: [String: Any] = ["connected": false, "status": ["key": key], "controls": [:]]
            pack.applyBackendPayload(["workbench": report])
            let text = TrainerTextToken(key: key)
            precondition(pack.statusTitle == text && pack.connectionDetailText == text)
            for language: TrainerPresentationLanguage in [.zhCN, .en] {
                precondition(strings.localized(key, language: language) != key)
            }
        }
        // A new observation without any text must drop the previous status.
        for connected in [true, false] {
            let report: [String: Any] = ["connected": connected, "controls": [:]]
            pack.applyBackendPayload(["workbench": report])
            let expected = TrainerTextToken(key: connected ? "host.connected" : "host.disconnected")
            precondition(pack.statusTitle == expected && pack.connectionDetailText == expected)
        }
    }

    static func main() {
        // InMemoryDefaults (tests/fixtures/swift) keeps this harness off the
        // real preferences directory; a real suite there cannot be cleaned up
        // afterwards.
        let defaults = InMemoryDefaults()

        let missingValue = TrainerLocalizationStore(defaults: defaults)
        checkPackConnectionText(missingValue)
        precondition(missingValue.language == .zhCN, "missing preference must default to zh-CN")
        precondition(missingValue.localized("host.modules.title") == "游戏模块", "zh-CN must load from the bundled strings table")
        precondition(missingValue.localized("host.language") == "语言", "zh-CN language menu must load from the bundled table")
        precondition(missingValue.localized("host.save.fileCount", arguments: ["3"]) == "3 个文件", "zh-CN argument substitution must use the shared table")
        precondition(missingValue.presentation("host.connected") == "已连接", "Host key presentation must resolve")
        precondition(
            missingValue.localized("host.timeWarp.error.verifyFailed", arguments: ["2", "1.5"])
                == "无法确认游戏速度是否已生效。",
            "zh-CN game speed errors must resolve without exposing implementation details"
        )
        precondition(missingValue.presentation("module-owned copy") == "module-owned copy", "module presentation must remain opaque")
        precondition(missingValue.localized("{1} / {0}", arguments: ["literal {1}", "literal {0}"]) == "literal {0} / literal {1}",
                     "Host interpolation must treat inserted arguments as opaque text")
        precondition(missingValue.string("{0} [{2}]", arguments: ["literal {2}"]) == "literal {2} []",
                     "missing template arguments must not erase literal argument text")

        let popup = TrainerPopupLabel(primary: "Exit 1", metadata: ["Combat", "Zeus", ""], warnings: ["Rerouted", ""])
        precondition(popup.plainText == "Exit 1 · Combat · Zeus · ⚠︎ Rerouted", "popup suffix formatting drifted")
        precondition(TrainerPopupLabel(primary: "Item", metadata: ["Inactive"], multiplicity: 2).plainText == "Item ×2 · Inactive", "popup multiplicity drifted")
        precondition(TrainerPopupLabel(primary: "Item", metadata: [""], warnings: [""], multiplicity: 1).plainText == "Item", "empty popup metadata added separators")
        print("host_popup_suffix_formatting_ok")

        // A module contributes its own namespace and resolver; Core stores only
        // the closure, so its tokens re-resolve on a language switch.
        let registered = missingValue.registerModulePresentation(prefix: "fixture.") { key, arguments, language in
            let tables: [String: [TrainerPresentationLanguage: String]] = [
                "fixture.ready": [.zhCN: "夹具就绪", .en: "Fixture Ready"],
                "fixture.count": [.zhCN: "共 {0} 项", .en: "{0} Items"],
            ]
            guard var value = tables[key]?[language] else { return key }
            for (index, argument) in arguments.enumerated() {
                value = value.replacingOccurrences(of: "{\(index)}", with: argument)
            }
            return value
        }
        precondition(registered, "valid non-overlapping module prefix must register")
        // Reject invalid, Host-overlapping and mutually overlapping prefixes.
        for badPrefix in ["", ".", "fixture", "fix", "h", "ho", "host", "host.", "host.ext.", "fixture.", "fixture.sub."] {
            let accepted = missingValue.registerModulePresentation(prefix: badPrefix) { key, _, _ in
                "HIJACK[\(badPrefix):\(key)]"
            }
            precondition(!accepted, "invalid or overlapping prefix must be rejected: \(badPrefix)")
        }
        precondition(missingValue.string(TrainerTextToken(key: "host.modules.title")) == "游戏模块",
                     "rejected overlapping prefix must not hijack Host keys")
        precondition(missingValue.string(TrainerTextToken(key: "fixture.sub.item")) == "fixture.sub.item",
                     "rejected sub-prefix must not override the owning module")
        precondition(missingValue.string(TrainerTextToken(key: "host.ext.item")) == "host.ext.item",
                     "rejected host sub-prefix must not claim host namespace")
        precondition(missingValue.string(TrainerTextToken(key: "alpha2.vital.health")) != "HIJACK[fixture:alpha2.vital.health]"
                     && missingValue.registerModulePresentation(prefix: "alpha.") { _, _, _ in "ALPHA" },
                     "disjoint sibling dot-terminated prefixes must still be allowed")
        precondition(missingValue.registerModulePresentation(prefix: "alpha2.") { _, _, _ in "ALPHA2" },
                     "prefix validation must distinguish alpha. from alpha2.")
        precondition(
            missingValue.string(TrainerTextToken(key: "fixture.ready")) == "夹具就绪",
            "a registered module namespace must resolve"
        )
        precondition(
            missingValue.string(TrainerTextToken(key: "fixture.count", arguments: ["4"])) == "共 4 项",
            "a module token must fill its arguments"
        )
        // The same receipt follows a language change. A raw runtime string
        // identical to a shared key, and an arbitrary Host key, stay literal.
        let sharedTitle = "host.control.movementSpeed"
        let literal = TrainerTextToken(key: "fixture.count", arguments: [sharedTitle])
        let nested = literal.resolvingSharedControlArgument(at: 0)
        let privateHostLiteral = TrainerTextToken(key: "fixture.count", arguments: ["host.modules.title"])
        let nestedAction = TrainerTextToken(key: "fixture.ready").about(nested)
        precondition(missingValue.string(nested) == "共 移动速度 项")
        precondition(missingValue.string(nestedAction) == "共 移动速度 项：夹具就绪")
        precondition(missingValue.string(literal) == "共 host.control.movementSpeed 项")
        precondition(missingValue.string(privateHostLiteral.resolvingSharedControlArgument(at: 0)) == "共 host.modules.title 项")
        precondition(
            missingValue.presentation("fixture.ready") == "夹具就绪",
            "module-owned keys must route through the module resolver"
        )
        precondition(
            missingValue.string(TrainerTextToken(key: "fixture.missing")) == "fixture.missing",
            "an unknown module key must render as its own identity"
        )
        // A message about an action names it first; both parts follow the language.
        let aboutAction = TrainerTextToken(key: "fixture.ready")
            .about(TrainerTextToken(key: "fixture.count", arguments: ["4"]))
        precondition(missingValue.string(aboutAction) == "共 4 项：夹具就绪", "a message must name its action")
        precondition(missingValue.string(TrainerTextToken(key: "fixture.ready")
                        .about(TrainerTextToken(key: "host.backend.operation.earlier"))) == "之前的操作：夹具就绪",
                     "a message about an unnamed earlier action must say so")
        precondition(aboutAction.about(nil) == aboutAction
                     && TrainerTextToken(key: "fixture.ready").about(TrainerTextToken(key: "")).action == nil,
                     "an unnamed action must leave the message as it is")
        // Search reads both shipped languages without changing the selected
        // presentation language or persisting a transient lookup preference.
        precondition(missingValue.localized("host.modules.title", language: .en) == "Game Modules")
        precondition(missingValue.string("host.save.fileCount", arguments: ["3"], language: .en) == "3 files")
        precondition(missingValue.string("fixture.count", arguments: ["4"], language: .en) == "4 Items")
        precondition(missingValue.string("fixture.ready", language: .zhCN) == "夹具就绪")
        precondition(missingValue.string("unowned {0} {1}", arguments: ["value"], language: .en) == "unowned value ")
        precondition(missingValue.language == .zhCN, "explicit lookups must preserve the selection")
        precondition(defaults.string(forKey: TrainerLocalizationStore.userDefaultsKey) == nil,
                     "explicit lookups must not persist a language change")

        defaults.set("fr", forKey: TrainerLocalizationStore.userDefaultsKey)
        let invalidValue = TrainerLocalizationStore(defaults: defaults)
        precondition(invalidValue.language == .zhCN, "invalid preference must fall back to zh-CN")
        precondition(TrainerLocalizationStore(defaults: defaults, defaultLanguage: .en).language == .en,
                     "an invalid preference must use the supplied default")

        let expectedLanguages: [([String], TrainerPresentationLanguage)] = [
            (["en-US"], .en), (["zh-Hans-CN", "en-CN"], .zhCN), (["en-CN", "zh-Hans-CN"], .en),
            (["zh-Hant-TW"], .zhCN), (["yue-Hant-HK"], .zhCN),
            (["fr-FR", "zh-Hans-FR", "en-FR"], .zhCN), (["fr-FR"], .en), ([], .en),
        ]
        for (identifiers, expected) in expectedLanguages {
            precondition(TrainerPresentationLanguage.preferred(from: identifiers) == expected,
                         "\(identifiers) must select \(expected)")
        }

        // SwiftUI can write a picker's current value back; that is not a choice.
        let followingDefaults = InMemoryDefaults()
        let following = TrainerLocalizationStore(defaults: followingDefaults, defaultLanguage: .en)
        following.language = .en
        precondition(followingDefaults.string(forKey: TrainerLocalizationStore.userDefaultsKey) == nil,
                     "rewriting the current language must not save it")
        following.language = .zhCN
        precondition(TrainerLocalizationStore(defaults: followingDefaults, defaultLanguage: .en).language == .zhCN,
                     "a chosen language must win over the default")

        var emitted: [TrainerPresentationLanguage] = []
        let subscription = missingValue.$language.sink { emitted.append($0) }
        missingValue.language = .en
        precondition(missingValue.string(nested) == "Movement Speed Items")
        precondition(missingValue.string(nestedAction) == "Movement Speed Items: Fixture Ready")
        precondition(missingValue.string(literal) == "host.control.movementSpeed Items")
        precondition(missingValue.string(privateHostLiteral.resolvingSharedControlArgument(at: 0)) == "host.modules.title Items")
        precondition(defaults.string(forKey: TrainerLocalizationStore.userDefaultsKey) == "en", "selection must persist")
        precondition(missingValue.localized("host.modules.title") == "Game Modules", "live selection must update lookup")
        precondition(missingValue.localized("host.language") == "Language", "live language menu must update")
        precondition(missingValue.localized("host.save.fileCount", arguments: ["3"]) == "3 files", "English argument substitution must update live")
        precondition(missingValue.presentation("host.connected") == "Connected", "Host key presentation must update live")
        precondition(
            missingValue.localized("host.timeWarp.error.verifyFailed", arguments: ["2", "1.5"])
                == "The game speed could not be confirmed.",
            "English game speed errors must update live without exposing implementation details"
        )
        precondition(
            missingValue.string(TrainerTextToken(key: "fixture.ready")) == "Fixture Ready",
            "a module token must re-resolve on a language switch"
        )
        precondition(
            missingValue.string(TrainerTextToken(key: "fixture.count", arguments: ["4"])) == "4 Items",
            "module arguments must re-resolve on a language switch"
        )
        precondition(missingValue.string(aboutAction) == "4 Items: Fixture Ready",
                     "an action's name must re-resolve on a language switch")
        // An empty or reserved prefix must fail closed even when ignored.
        let emptyPrefix = TrainerLocalizationStore(defaults: defaults)
        precondition(
            !emptyPrefix.registerModulePresentation(prefix: "") { key, _, _ in "MODULE[\(key)]" },
            "empty module prefix must return false"
        )
        precondition(
            emptyPrefix.string(TrainerTextToken(key: "host.modules.title")) == "Game Modules",
            "an empty module prefix must not hijack Host-owned keys"
        )
        precondition(
            emptyPrefix.presentation("host.disableAll") == "Disable All",
            "an empty module prefix must not hijack Host presentation"
        )
        precondition(
            emptyPrefix.string(TrainerTextToken(key: "unowned.key")) != "MODULE[unowned.key]",
            "an empty module prefix must not claim unowned keys"
        )

        // Building contexts via TrainerApplicationCoordinator registers every
        // module's presentation immediately without waiting for TrainerHostView.onAppear.
        struct AlphaModule: FixtureWorkbench {
            final class Model: TrainerHostModel {
                var connected: Bool { false }
                var connectionStatus: TrainerConnectionStatus { .module(.init(key: "alpha.ready")) }
                var connectionDetailText: TrainerTextToken { .init(key: "alpha.ready") }
                var hostActionsEnabled: Bool { true }
                func connectFromHost(reason: TrainerHostConnectReason) {}
                func disconnectFromHost() {}
                func refreshFromHost() {}
            }
            static let descriptor = GameModuleDescriptor(
                id: "alpha", displayName: "Alpha", targetProcessName: "MGTAlphaNone", targetBundleIdentifier: "test.alpha",
                expectedHostProtocolVersion: 6, expectedModuleProtocolVersion: 1, supportsSaveManagement: false
            )
            static let presentation = TrainerGamePresentation()
            static let presentationKeyPrefix = "alpha."
            @MainActor static func makeModel(services: TrainerModuleServices) -> Model { Model() }
            @MainActor static func makeContent(model: Model) -> some View { EmptyView() }
            static func presentationText(key: String, arguments: [String], language: TrainerPresentationLanguage) -> String {
                if key == "alpha.ready" { return language == .en ? "Alpha Ready" : "甲就绪" }
                return key
            }
        }
        struct BetaModule: FixtureWorkbench {
            final class Model: TrainerHostModel {
                var connected: Bool { false }
                var connectionStatus: TrainerConnectionStatus { .module(.init(key: "beta.ready")) }
                var connectionDetailText: TrainerTextToken { .init(key: "beta.ready") }
                var hostActionsEnabled: Bool { true }
                func connectFromHost(reason: TrainerHostConnectReason) {}
                func disconnectFromHost() {}
                func refreshFromHost() {}
            }
            static let descriptor = GameModuleDescriptor(
                id: "beta", displayName: "Beta", targetProcessName: "MGTBetaNone", targetBundleIdentifier: "test.beta",
                expectedHostProtocolVersion: 6, expectedModuleProtocolVersion: 1, supportsSaveManagement: false
            )
            static let presentation = TrainerGamePresentation()
            static let presentationKeyPrefix = "beta."
            @MainActor static func makeModel(services: TrainerModuleServices) -> Model { Model() }
            @MainActor static func makeContent(model: Model) -> some View { EmptyView() }
            static func presentationText(key: String, arguments: [String], language: TrainerPresentationLanguage) -> String {
                if key == "beta.ready" { return language == .en ? "Beta Ready" : "乙就绪" }
                return key
            }
        }
        let coordinatorLocalization = TrainerLocalizationStore(defaults: InMemoryDefaults())
        coordinatorLocalization.language = .en
        let alphaContext = FixtureGameContext<AlphaModule>(session: TrainerBackendSession.unavailableFixture(),
            logSink: TrainerLogSink(gameID: "alpha", homeDirectory: FileManager.default.temporaryDirectory))
        let betaContext = FixtureGameContext<BetaModule>(session: TrainerBackendSession.unavailableFixture(),
            logSink: TrainerLogSink(gameID: "beta", homeDirectory: FileManager.default.temporaryDirectory))
        defer {
            alphaContext.session.stop(suppressTerminationError: true)
            betaContext.session.stop(suppressTerminationError: true)
        }
        let coordinator = TrainerApplicationCoordinator(
            contexts: [alphaContext, betaContext],
            localization: coordinatorLocalization
        )
        precondition(coordinator.selectedGameID == "alpha", "coordinator selects initial module")
        precondition(coordinatorLocalization.string(TrainerTextToken(key: "alpha.ready")) == "Alpha Ready",
                     "selected context presentation must register before any view appears")
        precondition(coordinatorLocalization.string(TrainerTextToken(key: "beta.ready")) == "Beta Ready",
                     "unselected context presentation must also register before any view appears")
        precondition(coordinatorLocalization.string(TrainerTextToken(key: "host.save.fileCount", arguments: ["3"])) == "3 files",
                     "registered module prefixes must keep Host key argument resolution intact")
        for _ in 0..<100 {
            weak var releasedStore: TrainerLocalizationStore?
            autoreleasepool {
                let replacement = TrainerLocalizationStore(defaults: InMemoryDefaults())
                replacement.language = .en
                releasedStore = replacement
                alphaContext.registerPresentation(replacement)
                alphaContext.registerPresentation(replacement)
                precondition(replacement.string("alpha.ready") == "Alpha Ready",
                             "a replacement localization store inherited a dead store's registration")
            }
            precondition(releasedStore == nil, "context retained a short-lived localization store")
        }
        // Registering a broader parent prefix after a sub-prefix must also fail.
        precondition(missingValue.registerModulePresentation(prefix: "subonly.child.") { _, _, _ in "CHILD" })
        precondition(!missingValue.registerModulePresentation(prefix: "subonly.") { _, _, _ in "PARENT" },
                     "parent prefix overlapping an existing sub-prefix must be rejected")
        precondition(emitted == [.zhCN, .en], "published language must update live observers")
        precondition(TrainerLocalizationStore(defaults: defaults).language == .en, "saved selection must load on next launch")
        missingValue.language = .zhCN
        precondition(defaults.string(forKey: TrainerLocalizationStore.userDefaultsKey) == "zh-CN", "zh-CN selection must persist")
        precondition(TrainerLocalizationStore(defaults: defaults).language == .zhCN, "saved zh-CN selection must load on next launch")
        withExtendedLifetime(subscription) { }
        print("host_localization_behavior_ok")
    }
}
