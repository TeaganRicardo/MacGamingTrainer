import CoreFoundation
import Foundation

enum DeadCellsDescriptions {
    static func read(_ archive: URL) throws -> [String: [String: String]] {
        do {
            let pak = try DeadCellsPak(archive)
            let languages = try DeadCellsLocalization.read(pak)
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
        } catch let failure as DeadCellsCatalogError {
            throw WorkerFailure.invalid(failure.description)
        }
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
