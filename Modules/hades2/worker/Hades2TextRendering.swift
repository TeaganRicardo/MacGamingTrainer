import Foundation

struct Hades2OfficialDescription: Codable, Equatable {
    let text: String
    let unavailableValues: Bool
    let textId: String
}

/// Display labels strip control tokens; hover text resolves only values known offline.
enum Hades2TextRendering {
    // NSRegularExpression uses UTF-16 offsets, including when a token borders a combining mark.
    private static let brace = try! NSRegularExpression(pattern: #"\{([^{}]*)\}"#)
    private static let markup = try! NSRegularExpression(
        pattern: #"[（(][\s\x1c-\x1f]*#[A-Za-z0-9_]+[\s\x1c-\x1f]*[)）]|(?<![\p{L}\p{N}_])#[A-Za-z][A-Za-z0-9_]*(?![\p{L}\p{N}_])"#)
    private static let keyword = try! NSRegularExpression(pattern: #"\{\$Keywords\.([A-Za-z0-9_]+)\}"#)
    private static let resource = try! NSRegularExpression(pattern: #"^\{\$ResourceData\.([A-Za-z0-9_]+)\.Name\}"#)
    private static let spaces = try! NSRegularExpression(pattern: #"[\s\x1c-\x1f]{2,}"#)
    private static let beforePunctuation = try! NSRegularExpression(pattern: #"[\s\x1c-\x1f]+([,，。.!！?？:：;；])"#)
    private static let dot = try! NSRegularExpression(pattern: #"[\s\x1c-\x1f]*·[\s\x1c-\x1f]*"#)
    private static let punctuation = CharacterSet(charactersIn: ",，。.!！?？:：;；")
    private static let trim = CharacterSet(charactersIn: " \t\r\n·")
    private static let extraSpaces = try! NSRegularExpression(pattern: #"[ \t]+"#)
    private static let lineBreaks = try! NSRegularExpression(pattern: #"\n{3,}"#)
    private static let hoverPunctuation = try! NSRegularExpression(pattern: #" +([,，。.!！?？:：;；])"#)
    private static let chinese = try! NSRegularExpression(pattern: #"(?<=[\u3400-\u9fff]) +(?=[\u3400-\u9fff])"#)
    private static let english = try! NSRegularExpression(pattern: #"(…%?)(?=[A-Za-z])"#)

    static func clean(_ raw: String) -> String {
        var value = raw
        if let first = raw.utf8.firstIndex(of: 123) {
            // Drop complete nested tokens in one pass. Unmatched braces survive
            // until after the standalone # style cleanup, preserving word boundaries.
            var bytes = Array(raw.utf8[..<first])
            var open = [Int]()
            for byte in raw.utf8[first...] {
                if byte == 123 { open.append(bytes.count) }
                if byte == 125, let index = open.popLast() {
                    bytes.removeLast(bytes.count - index)
                } else {
                    bytes.append(byte)
                }
            }
            value = String(decoding: bytes, as: UTF8.self)
        }
        var space = false
        var needsFormatting = false
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 35, 123, 125, 183: needsFormatting = true
            case 9...13, 28...32:
                needsFormatting = space
                space = true
            default:
                let current = scalar.value > 127 && scalar.properties.isWhitespace
                needsFormatting = space && (current || punctuation.contains(scalar))
                space = current
            }
            if needsFormatting { break }
        }
        if needsFormatting {
            if value.utf8.contains(35) { value = markup.replace(value, with: "") }
            if value.utf8.contains(123) || value.utf8.contains(125) {
                value = String(value.unicodeScalars.filter { $0 != "{" && $0 != "}" })
            }
            value = beforePunctuation.replace(spaces.replace(value, with: " "), with: "$1")
            value = dot.replace(value, with: " · ")
        }
        if let first = value.unicodeScalars.first, let last = value.unicodeScalars.last,
           !trim.contains(first), !trim.contains(last) { return value }
        return value.trimmingCharacters(in: trim)
    }

    static func objective(_ raw: String, names: [String: String]) -> String {
        let title = raw.components(separatedBy: "{!Icons.ObjectiveSeparator}")[0]
        let action = keyword.substitute(title) { id, _ in names[id] ?? "" }
        return clean(action.replacingOccurrences(of: "{!Icons.Omega}", with: "Ω"))
    }

    static func omega(_ raw: String) -> String {
        clean(raw.replacingOccurrences(of: "{!Icons.Omega}", with: "Ω")
            .replacingOccurrences(of: "{!Icons.Omega_NoTooltip}", with: "Ω"))
    }

    private static let icons = ["Currency": "Money", "ManaCrystal": "Grasp"]
    private static let literal = ["Omega": "Ω", "Omega_NoTooltip": "Ω", "Slash": "/",
                                  "DivLong": "\n", "DivShort": "\n", "Clock": "◷"]

    private static func repeated(_ label: String, tail: String, names: [String: String]) -> Bool {
        var text = tail.drop(while: \.isWhitespace)
        while text.hasPrefix("{#"), let end = text.firstIndex(of: "}") {
            text = text[text.index(after: end)...].drop(while: \.isWhitespace)
        }
        if let key = resource.firstCapture(String(text)), names[key] == label { return true }
        guard text.hasPrefix(label) else { return false }
        return text.unicodeScalars.dropFirst(label.unicodeScalars.count).first?.isAlphanumeric != true
    }

    static func render(_ raw: String, id: String, language: String,
                       names: [String: String], growTimes: [String: Int]) -> Hades2OfficialDescription? {
        var unavailable = false
        func substitute(_ token: String, tail: String) -> String {
            if token.hasPrefix("#") || token == "RU" || token == "CF" { return "" }
            if let keyword = token.between("$Keywords.", ""),
               let label = names[String(keyword.prefix { $0 != ":" })], !label.isEmpty { return label }
            if let key = token.between("$ResourceData.", ".Name"),
               let label = names[key], !label.isEmpty { return label }
            if let seed = token.between("$GardenData.Seeds.", ".GrowTimeMax"),
               let time = growTimes[seed] { return String(time) }
            if var icon = token.between("!Icons.", "") {
                if icon.hasSuffix("_NoTooltip") { icon.removeLast("_NoTooltip".count) }
                if let symbol = literal[icon] { return symbol }
                if let label = names[icons[icon] ?? icon], !label.isEmpty {
                    return repeated(label, tail: tail, names: names) ? "" : " \(label) "
                }
            }
            unavailable = true
            return token.hasSuffix(":P") && !tail.hasPrefix("%") ? "…%" : "…"
        }

        var text = raw
        while text.utf8.contains(123) {
            let next = brace.substitute(text, transform: substitute)
            if next == text { break }
            text = next
        }
        guard !text.utf8.contains(123), !text.utf8.contains(125), text.unicodeScalars.contains(where: \.isAlphanumeric)
        else { return nil }

        text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        text = extraSpaces.replace(text, with: " ").components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        text = hoverPunctuation.replace(lineBreaks.replace(text, with: "\n\n"), with: "$1")
        if language == "zh-CN" { text = chinese.replace(text, with: "") }
        if language == "en" { text = english.replace(text, with: "$1 ") }
        return Hades2OfficialDescription(text: text, unavailableValues: unavailable, textId: id)
    }
}

private extension String {
    func between(_ prefix: String, _ suffix: String) -> String? {
        guard hasPrefix(prefix), hasSuffix(suffix) else { return nil }
        return String(dropFirst(prefix.count).dropLast(suffix.count))
    }
}

extension Unicode.Scalar {
    fileprivate var isAlphanumeric: Bool {
        switch properties.generalCategory {
        case .lowercaseLetter, .modifierLetter, .otherLetter, .titlecaseLetter, .uppercaseLetter,
             .decimalNumber, .letterNumber, .otherNumber: return true
        default: return false
        }
    }

    var isHades2Word: Bool { self == "_" || isAlphanumeric }
}

extension NSRegularExpression {
    fileprivate func replace(_ text: String, with template: String) -> String {
        stringByReplacingMatches(in: text, range: NSRange(location: 0, length: text.utf16.count), withTemplate: template)
    }

    func firstCapture(_ text: String) -> String? {
        let source = text as NSString
        guard let match = firstMatch(in: text, range: NSRange(location: 0, length: source.length)) else { return nil }
        return source.substring(with: match.range(at: 1))
    }

    fileprivate func substitute(_ text: String, transform: (String, String) -> String) -> String {
        let source = text as NSString
        var start = 0
        var result = ""
        for match in matches(in: text, range: NSRange(location: 0, length: source.length)) {
            result += source.substring(with: NSRange(location: start, length: match.range.location - start))
            start = NSMaxRange(match.range)
            result += transform(source.substring(with: match.range(at: 1)), source.substring(from: start))
        }
        result += source.substring(from: start)
        return result
    }
}
