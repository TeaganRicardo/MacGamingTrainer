import Foundation
import TrainerCore

/// Hades II copy and official descriptions. The shipped locale tables hold
/// display-ready wording; the Host passes its live language at this boundary.
enum Hades2Presentation {
    enum Key {
        static let prefix = "hades2."

        /// Surfaces an unnamespaced key in debug builds instead of shipping one
        /// that silently bypasses this catalogue.
        static func validate(_ key: String) -> String {
            assert(key.hasPrefix(prefix), "Hades presentation keys must be namespaced: \(key)")
            return key
        }
    }

    /// A module-owned presentation token.
    ///
    /// This is the Core `TrainerTextToken` type rather than a second one: the
    /// Host renders these tokens, so Core owns their shape. The module owns only
    /// the resolver that turns a key into wording.
    typealias Text = TrainerTextToken

    /// Builds a module-owned token, asserting the key namespace.
    static func token(_ key: String, arguments: [String] = []) -> Text {
        Text(key: Key.validate(key), arguments: arguments)
    }

    @MainActor
    static func traitLimitation(_ reason: String, using localization: TrainerLocalizationStore) -> String? {
        guard !reason.isEmpty else { return nil }
        let key = "hades2.traits.limitation.\(reason)"
        let message = localization.string(key)
        return message == key ? localization.string("hades2.traits.limitation.default") : message
    }

    @MainActor
    static func traitRarity(_ rarity: String, using localization: TrainerLocalizationStore) -> String {
        let key = "hades2.rarity." + rarity
        let localized = localization.string(key)
        return localized == key ? rarity : localized
    }

    @MainActor
    static func boonName(_ option: BoonOption, using localization: TrainerLocalizationStore) -> String {
        catalogName(zhCN: option.name, en: option.englishName, language: localization.language,
                    fallback: localization.string("hades2.spawn.unnamedEffect"))
    }

    @MainActor
    static func description(
        _ descriptions: [String: Hades2OfficialDescription],
        using localization: TrainerLocalizationStore
    ) -> String? {
        let english = localization.language == .en
        let active = english ? "en" : "zh-CN"
        let other = english ? "zh-CN" : "en"
        guard let description = descriptions[active] ?? descriptions[other] else { return nil }
        var text = description.text
        if descriptions[active] == nil {
            let label = english ? "hades2.description.officialChinese" : "hades2.description.officialEnglish"
            text = localization.string(label) + "\n" + text
        }
        if description.unavailableValues {
            text += "\n\n" + localization.string("hades2.description.contextUnavailable")
        }
        return text
    }

    struct Catalog {
        private let stringTable = TrainerModuleStringTable(moduleID: "hades2")

        func text(_ value: Text, language: TrainerPresentationLanguage) -> String {
            string(value.key, language: language, arguments: value.arguments)
        }

        func string(_ key: String, language: TrainerPresentationLanguage, arguments: [String] = []) -> String {
            if key == "hades2.lock.resource", arguments.count == 2 {
                let fallback = stringTable.string("hades2.resource.unnamed", language: language)
                return Hades2Presentation.catalogName(
                    zhCN: arguments[0], en: arguments[1], language: language, fallback: fallback
                )
            }
            return stringTable.string(key, language: language, arguments: arguments)
        }

        /// True when every shipped language defines this key. A drifting table
        /// pair would otherwise leave one language showing a raw key, which the
        /// parity test and this accessor both surface.
        func hasKey(_ key: String) -> Bool {
            stringTable.hasKey(key)
        }
    }

    static func catalogName(
        zhCN: String, en: String, language: TrainerPresentationLanguage, fallback: String
    ) -> String {
        let name = language == .en ? en : zhCN
        return name.isEmpty ? fallback : name
    }

    static let shared = Catalog()
}
