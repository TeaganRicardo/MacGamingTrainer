import Foundation

enum MGTMetadataJSON {
    static func decode(_ data: Data) throws -> Any {
        // The previous tool passed UTF-8 text to json.loads, not auto-detected JSON bytes.
        guard !data.starts(with: [0xef, 0xbb, 0xbf]), !data.contains(0),
              String(data: data, encoding: .utf8) != nil else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Expected UTF-8 JSON without a byte-order mark."))
        }
        // Keep JSONSerialization's lexical distinction between integer and floating values,
        // but don't let its platform-dependent duplicate-key handling pick the wrong member.
        let decoded = try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
        var members = JSONDuplicateMembers(data)
        guard let normalized = try members.removingEarlierMembers() else { return decoded }
        return try JSONSerialization.jsonObject(with: normalized, options: .fragmentsAllowed)
    }
}

/// Walk the already-validated structural tokens, leaving all untouched values byte-for-byte.
/// Every overwritten member has a following comma, even when its replacement comes last.
private struct JSONDuplicateMembers {
    let bytes: [UInt8]
    var index = 0
    var removed: [Range<Int>] = []

    init(_ data: Data) { bytes = Array(data) }

    mutating func removingEarlierMembers() throws -> Data? {
        try value()
        guard !removed.isEmpty else { return nil }
        var result = Data()
        var copied = 0
        for range in removed.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if range.lowerBound > copied { result.append(contentsOf: bytes[copied..<range.lowerBound]) }
            copied = max(copied, range.upperBound)
        }
        result.append(contentsOf: bytes[copied...])
        return result
    }

    var current: UInt8? { index < bytes.count ? bytes[index] : nil }
    mutating func whitespace() {
        while let c = current, [9, 10, 13, 32].contains(c) { index += 1 }
    }
    mutating func quoted() -> Range<Int> {
        let start = index
        index += 1
        while let c = current {
            index += 1
            if c == 34 { break }
            if c == 92, current != nil { index += 1 }
        }
        return start..<index
    }
    func requireValue(afterCommaBefore closing: UInt8) throws {
        if current == closing {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "JSON does not allow a trailing comma."))
        }
    }
    mutating func value() throws {
        whitespace()
        switch current {
        case 123: // {
            index += 1
            whitespace()
            var seen: [Data: Range<Int>] = [:]
            while current == 34 {
                let token = quoted()
                let inner = bytes[(token.lowerBound + 1)..<(token.upperBound - 1)]
                let key = try inner.contains(92)
                    ? Data(JSONDecoder().decode(String.self, from: Data(bytes[token])).utf8)
                    : Data(inner)
                whitespace()
                index += 1 // :
                try value()
                whitespace()
                let comma = current == 44
                if comma { index += 1 }
                if let earlier = seen.updateValue(token.lowerBound..<index, forKey: key) {
                    removed.append(earlier)
                }
                guard comma else { break }
                whitespace()
                try requireValue(afterCommaBefore: 125)
            }
            if current == 125 { index += 1 } // }
        case 91: // [
            index += 1
            whitespace()
            if current != 93 {
                try value()
                whitespace()
                while current == 44 {
                    index += 1
                    whitespace()
                    try requireValue(afterCommaBefore: 93)
                    try value()
                    whitespace()
                }
            }
            if current == 93 { index += 1 } // ]
        case 34:
            _ = quoted()
        default:
            while let c = current, ![9, 10, 13, 32, 44, 93, 125].contains(c) { index += 1 }
        }
    }
}
