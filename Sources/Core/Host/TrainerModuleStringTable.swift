import Foundation

/// Core JSON localization table loader and `{n}` placeholder formatter for game modules.
package struct TrainerModuleStringTable {
    private let tables: [TrainerPresentationLanguage: [String: String]]
    private let resolveArgumentKeys: Bool
    private let transform: (String, TrainerPresentationLanguage) -> String

    package init(
        tables: [TrainerPresentationLanguage: [String: String]],
        resolveArgumentKeys: Bool = true,
        transform: @escaping (String, TrainerPresentationLanguage) -> String = { text, _ in text }
    ) {
        self.tables = tables
        self.resolveArgumentKeys = resolveArgumentKeys
        self.transform = transform
    }

    package init(
        packLocation: GamePackLocation,
        tablePrefix: String? = nil,
        resolveArgumentKeys: Bool = true,
        transform: @escaping (String, TrainerPresentationLanguage) -> String = { text, _ in text }
    ) {
        let prefix = tablePrefix ?? packLocation.moduleID
        var loaded: [TrainerPresentationLanguage: [String: String]] = [:]
        for language in TrainerPresentationLanguage.allCases {
            let filename = "\(prefix).\(language.rawValue).json"
            guard let data = packLocation.resourceData(relativePath: filename),
                  let entries = Self.decodeTable(data) else {
                continue
            }
            loaded[language] = entries
        }
        self.init(tables: loaded, resolveArgumentKeys: resolveArgumentKeys, transform: transform)
    }

    package func string(
        _ key: String,
        language: TrainerPresentationLanguage,
        arguments: [String] = []
    ) -> String {
        let template = tables[language]?[key] ?? key
        let transformed = transform(template, language)
        return Self.substitute(transformed, arguments: arguments, dropUnfilled: true) { _, argument in
            if resolveArgumentKeys, hasKey(argument) {
                return string(argument, language: language)
            }
            return argument
        }
    }

    package func hasKey(_ key: String) -> Bool {
        TrainerPresentationLanguage.allCases.allSatisfy { tables[$0]?[key] != nil }
    }

    package static func decodeTable(_ data: Data) -> [String: String]? {
        try? TrainerJSON.moduleStringEntries(data)
    }

    package static func substitute(
        _ template: String,
        arguments: [String],
        dropUnfilled: Bool = false,
        map: (Int, String) -> String = { _, value in value }
    ) -> String {
        guard dropUnfilled || !arguments.isEmpty else { return template }
        let source = template as NSString
        guard source.range(of: "{", options: .literal).location != NSNotFound else { return template }
        var result = ""
        var cursor = 0
        for match in placeholders.matches(in: template, range: NSRange(location: 0, length: source.length)) {
            result += source.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            if let index = Int(source.substring(with: match.range(at: 1))), arguments.indices.contains(index) {
                result += map(index, arguments[index])
            } else if !dropUnfilled {
                result += source.substring(with: match.range)
            }
            cursor = NSMaxRange(match.range)
        }
        result += source.substring(from: cursor)
        return result
    }

    private static let placeholders = try! NSRegularExpression(pattern: #"\{(0|[1-9][0-9]*)\}"#)

    package static func dropUnfilledPlaceholders(_ text: String) -> String {
        substitute(text, arguments: [], dropUnfilled: true)
    }
}
