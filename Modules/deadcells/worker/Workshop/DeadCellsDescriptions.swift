import Foundation

enum DeadCellsDescriptions {
    static func read(_ archive: URL) throws -> [String: [String: String]] {
        do {
            let pak = try DeadCellsPak(archive)
            var languages = [String: [String: String]]()
            for (language, code) in [("en", "en"), ("zh-CN", "zh")] {
                let file = "lang/main.\(code).mo"
                if pak.contains(file) { languages[language] = try translations(pak.read(file)) }
            }
            let rows = try CastleDatabase.readSheets(pak.read("data.cdb"))["item"] ?? []
            var result = [String: [String: String]]()
            for row in rows {
                guard let id = row["id"] as? String, let group = row["group"] as? Int,
                      (0...7).contains(group) || [9, 12, 13, 14].contains(group) else { continue }
                var props = row["commonProps"] as? [String: Any] ?? [:]
                props.merge(row["props"] as? [String: Any] ?? [:]) { _, item in item }
                let keys = ["gameplayDesc", "ambiantDesc"].compactMap {
                    (row[$0] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                var localized = [String: String]()
                for (language, messages) in languages {
                    for key in keys where !key.isEmpty {
                        guard let message = messages[key] else { continue }
                        let text = plain(message, props: props)
                        if !text.isEmpty { localized[language] = text; break }
                    }
                }
                if !localized.isEmpty { result[id] = localized }
            }
            return result
        } catch CocoaError.fileNoSuchFile, CocoaError.fileReadNoSuchFile {
            return [:]
        } catch let failure as WorkshopError {
            throw WorkerFailure.invalid(failure.description)
        }
    }

    /// The game's MO records are UTF-8 even without a gettext Content-Type header.
    private static func translations(_ data: Data) throws -> [String: String] {
        let little: Bool
        switch Array(data.prefix(4)) {
        case [0xde, 0x12, 0x04, 0x95]: little = true
        case [0x95, 0x04, 0x12, 0xde]: little = false
        default: throw WorkshopError("Invalid game localization catalog.")
        }
        guard data.count >= 28 else { throw WorkshopError("Truncated game localization catalog.") }
        func word(_ offset: Int) -> Int {
            let raw = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }
            return Int(little ? raw.littleEndian : raw.bigEndian)
        }
        let count = word(8), sources = word(12), translations = word(16)
        guard word(4) == 0, max(sources, translations) + count * 8 <= data.count else {
            throw WorkshopError("Invalid game localization offset table.")
        }
        func record(_ index: Int) throws -> String {
            let length = word(index), start = word(index + 4)
            guard start + length <= data.count,
                  let value = String(data: data[start..<(start + length)], encoding: .utf8) else {
                throw WorkshopError("Invalid game localization record.")
            }
            return value
        }
        var table = [String: String]()
        for i in 0..<count {
            let source = try record(sources + 8 * i)
            table[source] = try record(translations + 8 * i)
        }
        return table
    }

    private static func plain(_ message: String, props: [String: Any]) -> String {
        let values = message.replacing(#/::([+$*]?)(\w+)::([%％])?/#) { match in
            let key = String(match.2)
            let suffix = String(match.3 ?? "")
            guard match.1.isEmpty, props[key + "IncPerTier"] == nil, let value = props[key] as? NSNumber,
                  CFGetTypeID(value) != CFBooleanGetTypeID() else { return "…" + suffix }
            return String(format: "%g", value.doubleValue * (suffix.isEmpty ? 1 : 100)) + suffix
        }
        let text = values.replacing(#/\{([^{}@]+)@([^{}]+)\}/#) { $0.2 == "img" ? "" : String($0.1) }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .map { line in line.replacing(#/\s+$/#, with: "") }
            .joined(separator: "\n")
    }
}
