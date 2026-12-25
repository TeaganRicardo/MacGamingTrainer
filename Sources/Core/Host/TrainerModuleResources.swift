import Foundation

/// Safe lookup for per-module packaged resources under `Modules/<moduleID>/`.
///
/// Production builds copy each module's `appResources` under
/// `Contents/Resources/Modules/<moduleID>/`; test harnesses may stage the same
/// layout beside the test binary or set `MGT_MODULE_RESOURCES_ROOT`.
package enum TrainerModuleResources {
    package static let rootEnvironmentKey = "MGT_MODULE_RESOURCES_ROOT"

    package static func url(
        moduleID: String,
        relativePath: String,
        extraRoots: [URL] = [],
        bundle: Bundle = .main,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL? {
        guard isSafeSegment(moduleID), isSafeRelativePath(relativePath) else { return nil }
        for root in searchRoots(extraRoots: extraRoots, bundle: bundle, environment: environment) {
            let moduleRoot = root.appendingPathComponent("Modules", isDirectory: true)
                .appendingPathComponent(moduleID, isDirectory: true)
                .standardizedFileURL
                .resolvingSymlinksInPath()
            let candidate = moduleRoot.appendingPathComponent(relativePath, isDirectory: false)
                .standardizedFileURL
                .resolvingSymlinksInPath()
            let prefix = moduleRoot.path.hasSuffix("/") ? moduleRoot.path : moduleRoot.path + "/"
            guard candidate.path.hasPrefix(prefix) else { continue }
            if FileManager.default.isReadableFile(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    package static func data(
        moduleID: String,
        relativePath: String,
        extraRoots: [URL] = [],
        bundle: Bundle = .main,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Data? {
        guard let resourceURL = url(
            moduleID: moduleID,
            relativePath: relativePath,
            extraRoots: extraRoots,
            bundle: bundle,
            environment: environment
        ) else {
            return nil
        }
        return try? Data(contentsOf: resourceURL)
    }

    package static func jsonObject(
        moduleID: String,
        relativePath: String,
        extraRoots: [URL] = [],
        bundle: Bundle = .main,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: Any]? {
        guard let payload = data(
            moduleID: moduleID,
            relativePath: relativePath,
            extraRoots: extraRoots,
            bundle: bundle,
            environment: environment
        ) else {
            return nil
        }
        return try? JSONSerialization.jsonObject(with: payload) as? [String: Any]
    }

    package static func url(in packLocation: GamePackLocation, relativePath: String) -> URL? {
        packLocation.resourceURL(relativePath: relativePath)
    }

    package static func data(in packLocation: GamePackLocation, relativePath: String) -> Data? {
        packLocation.resourceData(relativePath: relativePath)
    }

    package static func jsonObject(in packLocation: GamePackLocation, relativePath: String) -> [String: Any]? {
        guard let payload = data(in: packLocation, relativePath: relativePath) else {
            return nil
        }
        return try? JSONSerialization.jsonObject(with: payload) as? [String: Any]
    }

    private static func searchRoots(
        extraRoots: [URL],
        bundle: Bundle,
        environment: [String: String]
    ) -> [URL] {
        var roots: [URL] = []
        roots.append(contentsOf: extraRoots)
        if let rawOverride = environment[rootEnvironmentKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawOverride.isEmpty
        {
            roots.append(URL(fileURLWithPath: rawOverride, isDirectory: true))
        }
        if let resourceURL = bundle.resourceURL {
            roots.append(resourceURL)
        }
        roots.append(bundle.bundleURL)
        return roots
    }

    private static func isSafeSegment(_ value: String) -> Bool {
        guard !value.isEmpty,
              value != ".",
              value != "..",
              !value.contains("/"),
              !value.contains("\\")
        else {
            return false
        }
        return true
    }

    private static func isSafeRelativePath(_ value: String) -> Bool {
        guard !value.isEmpty,
              !value.hasPrefix("/"),
              !value.contains("\\")
        else {
            return false
        }
        let components = value.split(separator: "/", omittingEmptySubsequences: false)
        return !components.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." })
    }
}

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
        moduleID: String,
        tablePrefix: String? = nil,
        extraRoots: [URL] = [],
        bundle: Bundle = .main,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        resolveArgumentKeys: Bool = true,
        transform: @escaping (String, TrainerPresentationLanguage) -> String = { text, _ in text }
    ) {
        self.init(
            tablePrefix: tablePrefix ?? moduleID,
            resolveArgumentKeys: resolveArgumentKeys,
            transform: transform,
            loadData: { filename in
                TrainerModuleResources.data(
                    moduleID: moduleID,
                    relativePath: filename,
                    extraRoots: extraRoots,
                    bundle: bundle,
                    environment: environment
                )
            }
        )
    }

    package init(
        packLocation: GamePackLocation,
        tablePrefix: String? = nil,
        resolveArgumentKeys: Bool = true,
        transform: @escaping (String, TrainerPresentationLanguage) -> String = { text, _ in text }
    ) {
        self.init(
            tablePrefix: tablePrefix ?? packLocation.moduleID,
            resolveArgumentKeys: resolveArgumentKeys,
            transform: transform,
            loadData: { filename in
                packLocation.resourceData(relativePath: filename)
            }
        )
    }

    private init(
        tablePrefix: String,
        resolveArgumentKeys: Bool,
        transform: @escaping (String, TrainerPresentationLanguage) -> String,
        loadData: (String) -> Data?
    ) {
        var loaded: [TrainerPresentationLanguage: [String: String]] = [:]
        for language in TrainerPresentationLanguage.allCases {
            let filename = "\(tablePrefix).\(language.rawValue).json"
            guard let data = loadData(filename),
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
        guard let table = try? JSONDecoder().decode(EncodedTable.self, from: data),
              !table.hasExplicitVersion || hasVersionOneToken(data) else {
            return nil
        }
        return table.entries
    }

    private struct EncodedTable: Decodable {
        let entries: [String: String]
        let hasExplicitVersion: Bool

        private enum CodingKeys: String, CodingKey {
            case schemaVersion, entries
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            // Existing module tables without a header are the original v1 format.
            // An explicit version must be supported; null is not a legacy table.
            hasExplicitVersion = container.contains(.schemaVersion)
            if hasExplicitVersion {
                let version = try container.decode(Int.self, forKey: .schemaVersion)
                guard version == 1 else {
                    throw DecodingError.dataCorruptedError(
                        forKey: .schemaVersion, in: container,
                        debugDescription: "Unsupported module localization schema version"
                    )
                }
            }
            entries = try container.decode([String: String].self, forKey: .entries)
        }
    }

    /// JSONDecoder may round a fractional number to Int(1). After decoding
    /// the object, verify the explicit version is exactly one top-level integer
    /// token, not a decimal/exponent or duplicate key. Versioned module tables
    /// use UTF-8 JSON. Skip quoted strings and nested values; JSONDecoder remains
    /// responsible for validating JSON.
    private static func hasVersionOneToken(_ data: Data) -> Bool {
        let bytes = Array(data)
        var depth = 0
        var cursor = 0
        var found = false

        func skipWhitespace() {
            while cursor < bytes.count, [UInt8(9), 10, 13, 32].contains(bytes[cursor]) {
                cursor += 1
            }
        }

        while cursor < bytes.count {
            switch bytes[cursor] {
            case 0x7B, 0x5B: // { [
                depth += 1
            case 0x7D, 0x5D: // } ]
                depth -= 1
            case 0x22: // quote
                let start = cursor
                cursor += 1
                while cursor < bytes.count, bytes[cursor] != 0x22 {
                    cursor += bytes[cursor] == 0x5C ? 2 : 1 // escaped byte
                }
                guard cursor < bytes.count else { return false }
                let end = cursor
                cursor += 1
                skipWhitespace()
                if depth == 1, cursor < bytes.count, bytes[cursor] == 0x3A,
                   (try? JSONDecoder().decode(String.self, from: Data(bytes[start...end]))) == "schemaVersion" {
                    guard !found else { return false }
                    cursor += 1
                    skipWhitespace()
                    guard cursor < bytes.count, bytes[cursor] == 0x31 else { return false }
                    cursor += 1
                    skipWhitespace()
                    guard cursor < bytes.count, [UInt8(0x2C), 0x7D].contains(bytes[cursor]) else { return false }
                    found = true
                }
                continue
            default:
                break
            }
            cursor += 1
        }
        return found
    }

    package static func substitute(
        _ template: String,
        arguments: [String],
        dropUnfilled: Bool = false,
        map: (Int, String) -> String = { _, value in value }
    ) -> String {
        let source = template as NSString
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
