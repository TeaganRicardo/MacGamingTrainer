import Foundation

/// A single language snapshot. Name inheritance can span all text files. Only Help,
/// Trait, Screen and Misc records may supply descriptions or their parent links.
final class Hades2TextIndex {
    private let language: String
    private(set) var displayNames: [String: String] = [:]
    private(set) var descriptions: [String: String] = [:]
    private(set) var inheritedFrom: [String: String] = [:]
    private(set) var keywords: [String: String] = [:]
    private(set) var growTimes: [String: Int] = [:]
    private var rendered: [String: Hades2OfficialDescription?] = [:]

    init(language: String, sources: [(String, Data)] = [], approved: Set<String> = [], garden: Data? = nil) {
        self.language = language
        var parents: [String: String] = [:]
        var objectives = [(String, String)]()
        var omega: [String: String] = [:]
        for (path, data) in sources {
            let allowDescription = approved.contains(path)
            let fields = Hades2TextFields(data)
            fields.records { id, region in
                if displayNames[id] == nil, let raw = fields.field("DisplayName", in: region)?.value {
                    displayNames[id] = Hades2TextRendering.clean(raw)
                    if id.hasPrefix("Objective_") { objectives.append((id, raw)) }
                    if raw.contains("{!Icons.Omega") { omega[id] = Hades2TextRendering.omega(raw) }
                }
                if allowDescription, descriptions[id] == nil, let raw = fields.field("Description", in: region)?.value {
                    descriptions[id] = raw
                }
                if let parent = fields.field("InheritFrom", in: region, array: true)?.value {
                    if parents[id] == nil { parents[id] = parent }
                    if allowDescription, inheritedFrom[id] == nil { inheritedFrom[id] = parent }
                }
            }
        }
        // Keep inheritance iterative even for malformed cycles. The first non-empty
        // label in the chain wins; an empty description, on the other hand, is final.
        for id in parents.keys {
            var current = id
            var seen = Set<String>()
            while displayNames[current]?.isEmpty != false,
                  let parent = parents[current], !parent.isEmpty, seen.insert(current).inserted {
                current = parent
            }
            if let value = displayNames[current], !value.isEmpty {
                for child in seen { displayNames[child] = value }
            }
        }
        for (id, raw) in objectives {
            let title = Hades2TextRendering.objective(raw, names: displayNames)
            displayNames[id] = title
        }
        keywords = displayNames
        keywords.merge(omega) { _, replacement in replacement }
        if let garden { growTimes = Self.seedTimes(String(decoding: Hades2TextFields(garden).bytes, as: UTF8.self)) }
    }

    func description(for id: String) -> Hades2OfficialDescription? {
        if let cached = rendered[id] { return cached }
        var current = id
        var seen = Set<String>()
        var value: Hades2OfficialDescription?
        while !current.isEmpty && seen.insert(current).inserted {
            if let raw = descriptions[current] {
                value = Hades2TextRendering.render(raw, id: current, language: language,
                                                   names: keywords, growTimes: growTimes)
                break
            }
            guard let parent = inheritedFrom[current] else { break }
            current = parent
        }
        rendered.updateValue(value, forKey: id)
        return value
    }

    private static func seedTimes(_ source: String) -> [String: Int] {
        let seeds = try! NSRegularExpression(pattern: #"(?m)^\tSeeds\s*=\s*\{([\s\S]*?)^\t\}"#)
        guard let block = seeds.firstCapture(source) else { return [:] }
        let entry = try! NSRegularExpression(pattern:
            #"(?m)^\t\t([A-Za-z0-9_]+)\s*=\s*\{([\s\S]*?)(?=^\t\t[A-Za-z0-9_]+\s*=\s*\{|\z)"#)
        let growth = try! NSRegularExpression(pattern: #"(?m)^\t\t\tGrowTimeMax\s*=\s*(\d+(?:\.\d+)?)"#)
        let content = block as NSString
        var times: [String: Int] = [:]
        for match in entry.matches(in: block, range: NSRange(location: 0, length: content.length)) {
            if let digits = growth.firstCapture(content.substring(with: match.range(at: 2))),
               let number = Double(digits), let value = Int(exactly: number) {
                times[content.substring(with: match.range(at: 1))] = value
            }
        }
        return times
    }
}

/// Parse just the four fields used by the installed-text lookup. Id bounds the record;
/// fields are found independently, so malformed markup cannot swallow later records.
private struct Hades2TextFields {
    let bytes: [UInt8]

    static func decode(_ data: Data) -> String {
        let start = data.starts(with: [0xef, 0xbb, 0xbf]) ? 3 : 0
        return String(decoding: data.dropFirst(start), as: UTF8.self)
    }

    init(_ data: Data) {
        // The source reader folds CRLF and CR into LF. Do this once by byte;
        // Foundation's two whole-string replacement passes dominate a cold load.
        var input = Array(Self.decode(data).utf8)
        if var write = input.firstIndex(of: 13) {
            var read = write
            while read < input.count {
                let c = input[read]
                read += 1
                if c == 13, read < input.count, input[read] == 10 { read += 1 }
                input[write] = c == 13 ? 10 : c
                write += 1
            }
            input.removeLast(input.count - write)
        }
        bytes = input
    }

    func records(_ consume: (String, Range<Int>) -> Void) {
        var record = field("Id", in: bytes.indices)
        while let current = record {
            record = field("Id", in: current.end..<bytes.count)
            var end = record?.start ?? bytes.count
            if record == nil, end - current.end > 8192 {
                // The final-record limit is in Unicode scalars, not UTF-8 bytes.
                var remaining = 8192
                for index in current.end..<end where bytes[index] & 0xc0 != 0x80 {
                    if remaining == 0 { end = index; break }
                    remaining -= 1
                }
            }
            consume(current.value, current.end..<end)
        }
    }

    private func isBoundary(_ index: Int) -> Bool {
        if index == 0 { return true }
        var start = index - 1
        let c = bytes[start]
        if c < 128 { return !(c == 95 || (48...57).contains(c) || (65...90).contains(c) || (97...122).contains(c)) }
        while bytes[start] & 0xc0 == 0x80 { start -= 1 }
        return !String(decoding: bytes[start..<index], as: UTF8.self).unicodeScalars.first!.isHades2Word
    }

    private func skipSpace(_ index: inout Int, to end: Int) {
        while index < end {
            switch bytes[index] {
            case 9...13, 28...32: index += 1
            case 128...255:
                let s = String(decoding: bytes[index..<min(end, index + 4)], as: UTF8.self).unicodeScalars.first!
                guard s.properties.isWhitespace else { return }
                index += s.utf8.count
            default: return
            }
        }
    }

    func field(_ name: StaticString, in region: Range<Int>, array: Bool = false) -> (start: Int, end: Int, value: String)? {
        name.withUTF8Buffer { key in
            let end = region.upperBound
            for start in region where bytes[start] == key[0] {
                var i = start + key.count
                guard i < end, bytes[start..<i].elementsEqual(key), isBoundary(start) else { continue }
                skipSpace(&i, to: end)
                guard i < end, bytes[i] == 61 else { continue } // =
                i += 1
                skipSpace(&i, to: end)
                if array, i < end, bytes[i] == 123 { // {
                    i += 1
                    skipSpace(&i, to: end)
                }
                guard i < end, bytes[i] == 34 else { continue }
                i += 1
                let valueStart = i
                var escaped = false
                while i < end && bytes[i] != 34 {
                    if bytes[i] == 92 {
                        i += 1
                        if i == end || bytes[i] == 10 { break }
                        escaped = true
                    }
                    i += 1
                }
                guard i < end, bytes[i] == 34 else { continue }
                let raw = bytes[valueStart..<i]
                return (start, i + 1, escaped ? Self.unescape(raw) : String(decoding: raw, as: UTF8.self))
            }
            return nil
        }
    }

    private static func unescape(_ raw: ArraySlice<UInt8>) -> String {
        var output = [UInt8]()
        var input = raw.makeIterator()
        while let byte = input.next() {
            guard byte == 92, let next = input.next() else { output.append(byte); continue }
            switch next {
            case 34, 92: output.append(next)
            case 110: output.append(10)
            case 114: output.append(13)
            case 116: output.append(9)
            default: output.append(92); output.append(next)
            }
        }
        return String(decoding: output, as: UTF8.self)
    }
}
