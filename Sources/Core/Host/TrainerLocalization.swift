import Foundation
import Combine
import SwiftUI

@MainActor
public final class TrainerLocalizationStore: ObservableObject {
    public static let userDefaultsKey = "presentationLanguage"

    @Published public var language: TrainerPresentationLanguage {
        didSet {
            // Store only a real choice, so an App without one keeps following macOS.
            guard language != oldValue else { return }
            defaults.set(language.rawValue, forKey: Self.userDefaultsKey)
            languageChanges.send()
        }
    }
    /// After the change, where `objectWillChange` is before it: for text that is resolved ahead of a view.
    let languageChanges = PassthroughSubject<Void, Never>()

    private let defaults: UserDefaults
    private var moduleResolvers: [String: (String, [String], TrainerPresentationLanguage) -> String] = [:]
    private var hostTables: [TrainerPresentationLanguage: HostTable] = [:]

    /// Only the bundled Host templates are fixed for the life of the process.
    /// Resolve Pack strings and substitute the current arguments on every use.
    private struct HostTable {
        let bundle: Bundle
        private var templates: [Data: String] = [:]

        init(_ language: TrainerPresentationLanguage) {
            let url = Bundle.standard.url(forResource: language.rawValue, withExtension: "lproj")
            bundle = url.flatMap(Bundle.init(url:)) ?? Bundle.standard
        }

        mutating func template(for key: String) -> String {
            // Bundle keys are literal, including canonically equivalent spellings.
            let id = Data(key.utf8)
            if let value = templates[id] { return value }
            let value = bundle.localizedString(forKey: key, value: key, table: "Host")
            if value != key, key.hasPrefix("host.") { templates[id] = value }
            return value
        }
    }

    /// `defaultLanguage` applies until the user picks a language from the menu.
    public init(defaults: UserDefaults = .standard, defaultLanguage: TrainerPresentationLanguage = .zhCN) {
        self.defaults = defaults
        self.language = TrainerPresentationLanguage(rawValue: defaults.string(forKey: Self.userDefaultsKey) ?? "") ?? defaultLanguage
    }

    public func localized(_ key: String, arguments: [String] = []) -> String {
        localized(key, language: language, arguments: arguments)
    }

    public func localized(_ key: String, language: TrainerPresentationLanguage, arguments: [String] = []) -> String {
        let value = hostTables[language, default: HostTable(language)].template(for: key)
        return TrainerModuleStringTable.substitute(value, arguments: arguments)
    }

    /// Resolve only Host-owned presentation keys. Module/game copy stays
    /// opaque here and remains owned by the module presentation layer.
    public func presentation(_ value: String, arguments: [String] = []) -> String {
        if isModuleOwned(value) { return string(value, arguments: arguments) }
        guard value.hasPrefix("host.") else { return value }
        return localized(value, arguments: arguments)
    }

    /// Register a module's presentation resolver when its context is built.
    ///
    /// This is a game-agnostic seam: the module supplies a closure that maps its
    /// own key namespace to text, and the Host simply re-resolves tokens when the
    /// language changes. Prefixes must be non-empty, dot-terminated, disjoint from
    /// `host.`, and non-overlapping across registered modules.
    @discardableResult
    public func registerModulePresentation(
        prefix: String,
        resolver: @escaping (String, [String], TrainerPresentationLanguage) -> String
    ) -> Bool {
        guard canRegisterModulePresentation(prefix: prefix) else { return false }
        moduleResolvers[prefix] = resolver
        return true
    }

    /// Whether a module may own `prefix`, now or once the module that owns `replaced` has left.
    func canRegisterModulePresentation(prefix: String, replacing replaced: String = "") -> Bool {
        Self.isValidModulePrefix(prefix) && !Self.prefixOverlaps(prefix, "host.")
            && !moduleResolvers.keys.contains { $0 != replaced && Self.prefixOverlaps(prefix, $0) }
    }

    func unregisterModulePresentation(prefix: String) {
        moduleResolvers.removeValue(forKey: prefix)
    }

    private static func isValidModulePrefix(_ prefix: String) -> Bool {
        prefix.count > 1 && prefix.hasSuffix(".")
    }

    static func prefixOverlaps(_ lhs: String, _ rhs: String) -> Bool {
        lhs.hasPrefix(rhs) || rhs.hasPrefix(lhs)
    }

    /// Resolve one token from whichever layer owns it.
    ///
    /// Order is deliberate: an explicitly registered module resolver wins, then
    /// the shared Host table, then the key itself. An unknown key renders as
    /// its own identity so a missing entry is visible instead of blank.
    public func string(_ token: TrainerTextToken) -> String {
        let text = string(token.key, arguments: resolveSharedControlArguments(token.arguments, at: token.sharedControlArguments))
        guard let action = token.action else { return text }
        let title = string(action.key, arguments: resolveSharedControlArguments(action.arguments, at: action.sharedControlArguments))
        return localized("host.backend.error.about", arguments: [title, text])
    }

    private func resolveSharedControlArguments(_ arguments: [String], at indices: Set<Int>) -> [String] {
        guard !indices.isEmpty else { return arguments }
        return arguments.enumerated().map { index, argument in
            indices.contains(index) ? localized(argument) : argument
        }
    }

    public func string(_ key: String, arguments: [String] = []) -> String {
        string(key, arguments: arguments, language: language)
    }

    public func string(_ key: String, arguments: [String] = [], language: TrainerPresentationLanguage) -> String {
        if let resolved = resolveModule(key, arguments: arguments, language: language) { return resolved }
        if key.hasPrefix("host.") { return localized(key, language: language, arguments: arguments) }
        // A key with no owning table and no arguments is not copy, it is a
        // defect. Showing the raw key makes that visible; a missing `{0}`
        // argument is dropped rather than rendered, because a literal "{0}" in
        // player-facing text is worse than a missing value.
        return substitute(key, arguments: arguments, dropUnfilled: true)
    }

    private func isModuleOwned(_ key: String) -> Bool {
        moduleResolvers.keys.contains { key.hasPrefix($0) }
    }

    private func resolveModule(_ key: String, arguments: [String], language: TrainerPresentationLanguage) -> String? {
        for (prefix, resolver) in moduleResolvers where key.hasPrefix(prefix) {
            return resolver(key, arguments, language)
        }
        return nil
    }

    private func substitute(_ template: String, arguments: [String]) -> String {
        substitute(template, arguments: arguments, dropUnfilled: false)
    }

    /// Replace `{n}` placeholders.
    ///
    /// `dropUnfilled` removes placeholders that have no argument instead of
    /// leaving them visible, which is what an unresolved key needs.
    private func substitute(_ template: String, arguments: [String], dropUnfilled: Bool) -> String {
        TrainerModuleStringTable.substitute(template, arguments: arguments, dropUnfilled: dropUnfilled)
    }
}

private extension Bundle {
    static let standard = Bundle.main
}

package struct TrainerLanguageCommands: Commands {
    @ObservedObject private var localization: TrainerLocalizationStore

    package init(localization: TrainerLocalizationStore) {
        _localization = ObservedObject(wrappedValue: localization)
    }

    package var body: some Commands {
        CommandMenu(localization.localized("host.language")) {
            Picker(localization.localized("host.language"), selection: $localization.language) {
                Text(localization.localized("host.language.zhCN")).tag(TrainerPresentationLanguage.zhCN)
                Text(localization.localized("host.language.en")).tag(TrainerPresentationLanguage.en)
            }
        }
    }
}
