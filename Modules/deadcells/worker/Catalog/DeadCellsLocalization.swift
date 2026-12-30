import Foundation

enum DeadCellsLocalization {
    static func read(_ pak: DeadCellsPak) throws -> [String: [String: String]] {
        var languages = [String: [String: String]]()
        for (language, code) in [("en", "en"), ("zh-CN", "zh")] {
            let file = "lang/main.\(code).mo"
            if pak.contains(file) { languages[language] = try translations(pak.read(file)) }
        }
        return languages
    }

    /// The game's MO records are UTF-8 even without a gettext Content-Type header.
    private static func translations(_ data: Data) throws -> [String: String] {
        let little: Bool
        switch Array(data.prefix(4)) {
        case [0xde, 0x12, 0x04, 0x95]: little = true
        case [0x95, 0x04, 0x12, 0xde]: little = false
        default: throw DeadCellsCatalogError("Invalid game localization catalog.")
        }
        guard data.count >= 28 else { throw DeadCellsCatalogError("Truncated game localization catalog.") }
        func word(_ offset: Int) -> Int {
            let raw = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }
            return Int(little ? raw.littleEndian : raw.bigEndian)
        }
        let count = word(8), sources = word(12), translations = word(16)
        guard word(4) == 0, max(sources, translations) + count * 8 <= data.count else {
            throw DeadCellsCatalogError("Invalid game localization offset table.")
        }
        func record(_ index: Int) throws -> String {
            let length = word(index), start = word(index + 4)
            guard start + length <= data.count,
                  let value = String(data: data[start..<(start + length)], encoding: .utf8) else {
                throw DeadCellsCatalogError("Invalid game localization record.")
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
}
