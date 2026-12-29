import Foundation

/// Read the few syntactic facts needed by routing without importing tests.
/// This is a lexical reader, not a Python interpreter: unusual or malformed
/// path expressions may add a consumer, but never justify narrowing the run.
struct PythonFacts {
    let directories: Set<String>
    let platform: String

    init(_ text: String, path: String? = nil) {
        // The token reader and the lines used for source positions must see
        // identical Python newlines. Most tracked sources already use LF.
        let source = text.utf8.contains(13)
            ? text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n") : text
        let header = Self.platformHeader(source)
        var reader = PythonSourceReader(source)
        let statements = reader.statements()
        platform = header ?? (reader.uncertain || statements.contains(where: Self.hasUnfinishedAssignment)
                              ? "both" : Self.legacyPlatform(statements))
        var used = Set<String>()
        if let path, text.contains("__file__") {
            used = Self.packScans(path, statements)
        }
        guard text.contains("tests") else { directories = used; return }
        if reader.uncertain { directories = used.union(["tests"]); return }

        let lines = source.components(separatedBy: "\n")
        var named = [String: Bool]()
        for statement in statements {
            let tokens = statement.tokens
            for i in Self.assignments(tokens) {
                guard i > 0, case let .name(name) = tokens[i - 1].kind else { continue }
                if i > 1 && tokens[i - 2].symbol != "=" { continue }
                let rhs = tokens[(i + 1)...]
                let nested = Self.pathHasDirectory(rhs, level: 0, wholeExpression: true)
                named[name] = (named[name] ?? true) && nested
            }
        }

        let compounds: Set<String> = ["if", "elif", "else", "for", "while", "try", "except", "finally",
                                       "with", "def", "class", "async", "match", "case"]
        for statement in statements {
            let tokens = statement.tokens
            guard let first = tokens.first, let last = tokens.last else { continue }
            if !compounds.contains(first.name ?? ""),
               lines.indices.contains(first.line), lines.indices.contains(last.endLine),
               lines[first.line...last.endLine].contains(where: { $0.contains("sys.path") }) {
                continue
            }
            for i in tokens.indices {
                let token = tokens[i]
                if case let .interpolated(raw) = token.kind {
                    if raw.contains("tests") { used.formUnion(Self.interpolatedDirectories(raw)) }
                    continue
                }
                guard let value = token.literal, let directory = Self.sharedDirectory(value) else { continue }
                if i > 1 && tokens[i - 1].symbol == "/" && tokens[i - 1].depth == token.depth {
                    let left = tokens[i - 2]
                    // Ignore only a proven descent into a named directory.
                    if let name = left.name, named[name] == true,
                       i == 2 || Self.expressionBoundary(tokens[i - 3], at: token.depth) { continue }
                    if Self.pathHasDirectory(tokens[..<(i - 1)], level: token.depth) { continue }
                }
                // A known child limits the directory dependency. For example,
                // (module / "tests" / "pack_parity").glob(...) does not scan
                // every top-level Python test. Keep dynamic paths conservative.
                if i + 2 < tokens.count, tokens[i + 1].symbol == "/", tokens[i + 1].depth == token.depth,
                   let child = tokens[i + 2].literal, child.range(of: #"\A[A-Za-z0-9_-]+\z"#, options: .regularExpression) != nil,
                   i + 3 == tokens.count || [")", "]", ",", "/"].contains(tokens[i + 3].symbol),
                   !tokens.dropFirst(i + 3).contains(where: {
                       ["parent", "parents", "with_name"].contains($0.name) || $0.literal?.contains("..") == true
                   }) {
                    used.insert(directory + "/" + child)
                } else {
                    used.insert(directory)
                }
            }
        }
        directories = used
    }

    /// A Python reader can enumerate top-level Pack tests without naming
    /// them. Track paths anchored at __file__, union possible assignments
    /// and keep the existing shared-directory analysis independent.
    private static func packScans(_ file: String, _ statements: [PythonStatement]) -> Set<String> {
        typealias Paths = Set<[String]>
        // Bound ambiguous paths from repeated assignments. Beyond the
        // limit retain every Pack consumer this statement could describe.
        let alternativeLimit = 64
        var aliases = [String: Paths]()
        var literals = [String: Set<String>]()
        var scans = Set<String>()
        func append(_ child: String, to paths: Paths) -> Paths {
            guard !child.hasPrefix("/") else { return [] }
            let parts = child.split(separator: "/").prefix { !$0.contains("*") && !$0.contains("?") && !$0.contains("[") }
            return Set(paths.map { path in
                var result = path
                for part in parts where part != "." {
                    if part == ".." { _ = result.popLast() } else { result.append(String(part)) }
                }
                return result
            })
        }
        func record(_ paths: Paths) {
            for path in paths where path.count == 3 && path[0] == "Modules" && path[2] == "tests" {
                scans.insert(path.joined(separator: "/"))
            }
        }
        // Both / and joinpath accept literal path components or names
        // bound to them. Keep alternatives for conditionally assigned names.
        func descend(_ token: PythonToken, from paths: inout Paths) -> Bool {
            if let child = token.literal {
                paths = append(child, to: paths)
                return true
            }
            // The name may also have a computed value. Retain any
            // known reader of the directory before following literal bindings.
            record(paths)
            guard let name = token.name, let children = literals[name] else { return false }
            guard children.count <= alternativeLimit / max(1, paths.count) else {
                scans.insert("Modules")
                return false
            }
            paths = children.reduce(into: Paths()) { $0.formUnion(append($1, to: paths)) }
            return true
        }
        for statement in statements {
            let tokens = statement.tokens
            let targets = assignments(tokens)
            let names = targets.compactMap { i -> String? in
                guard i > 0 else { return nil }
                if i > 2, tokens[1].symbol == ":" { return tokens[0].name }
                return tokens[i - 1].name
            }
            if let last = targets.last, last + 2 == tokens.count, let child = tokens.last?.literal {
                for name in names { literals[name, default: []].insert(child) }
            }
            expression: for start in tokens.indices {
                guard let name = tokens[start].name else { continue }
                var paths: Paths
                var i = start + 1
                if name == "Path", i + 2 < tokens.count, tokens[i].symbol == "(",
                   tokens[i + 1].name == "__file__", tokens[i + 2].symbol == ")" {
                    paths = [file.components(separatedBy: "/")]
                    i += 3
                } else if let known = aliases[name] {
                    paths = known
                } else { continue }
                while i < tokens.count {
                    if tokens[i].symbol == ")" { i += 1; continue }
                    guard i + 1 < tokens.count else { break }
                    if tokens[i].symbol == "/" {
                        guard descend(tokens[i + 1], from: &paths) else { continue expression }
                        i += 2
                        continue
                    }
                    guard tokens[i].symbol == ".", let member = tokens[i + 1].name else { break }
                    i += 2
                    if member == "parent" {
                        paths = Set(paths.map { Array($0.dropLast()) })
                    } else if member == "parents", i + 2 < tokens.count, tokens[i].symbol == "[",
                              case let .index(n) = tokens[i + 1].kind, tokens[i + 2].symbol == "]" {
                        paths = Set(paths.compactMap { n < $0.count ? Array($0.dropLast(n + 1)) : nil })
                        i += 3
                    } else if member == "resolve", i + 1 < tokens.count,
                              tokens[i].symbol == "(", tokens[i + 1].symbol == ")" {
                        i += 2
                    } else if member == "joinpath", i < tokens.count, tokens[i].symbol == "(" {
                        i += 1
                        while i < tokens.count && tokens[i].symbol != ")" {
                            guard descend(tokens[i], from: &paths) else { continue expression }
                            i += 1
                            guard i < tokens.count else { continue expression }
                            if tokens[i].symbol == "," { i += 1 }
                            else if tokens[i].symbol != ")" { record(paths); continue expression }
                        }
                        guard i < tokens.count else { continue expression }
                        i += 1
                    } else {
                        guard ["glob", "rglob", "iterdir"].contains(member), i < tokens.count,
                              tokens[i].symbol == "(" else { continue expression }
                        if member == "glob", i + 2 < tokens.count, let pattern = tokens[i + 1].literal,
                           tokens[i + 2].symbol == ")" {
                            record(append(pattern, to: paths))
                        } else { record(paths) }
                        continue expression
                    }
                }
                guard i == tokens.count else { continue }
                guard let last = targets.last, last < start,
                      tokens[(last + 1)..<start].allSatisfy({ $0.symbol == "(" }) else { continue }
                for target in names {
                    aliases[target, default: []].formUnion(paths)
                    if aliases[target, default: []].count > alternativeLimit { return ["Modules"] }
                }
            }
        }
        return scans
    }

    static func sharedDirectory(_ literal: String) -> String? {
        let path = literal.drop(while: { $0 == "." || $0 == "/" })
        guard path == "tests" || path.hasPrefix("tests/") else { return nil }
        var components: [Substring] = []
        for part in path.split(separator: "/") where part != "." {
            // A glob reads every matching file below its fixed directory,
            // including additions and deletions that no source names.
            if part.contains("*") || part.contains("?") || part.contains("[") {
                return components.joined(separator: "/")
            }
            if part == ".." { return "tests" }
            components.append(part)
        }
        guard let name = components.last, !name.contains(".") else { return nil }
        return components.joined(separator: "/")
    }

    private static func interpolatedDirectories(_ raw: String) -> Set<String> {
        var result = Set<String>()
        let chars = Array(raw)
        var literal = "", expression = "", depth = 0, index = 0
        func record(_ text: String) {
            if let value = PythonSourceReader.decode(text), let path = sharedDirectory(value) { result.insert(path) }
        }
        while index < chars.count {
            let c = chars[index]; index += 1
            if depth == 0 {
                if c == "{" || c == "}" {
                    if index < chars.count, chars[index] == c { literal.append(c); index += 1 }
                    else if c == "{" { record(literal); literal.removeAll(keepingCapacity: true); depth = 1 }
                    else { return ["tests"] }
                } else { literal.append(c) }
            } else if c == "}" {
                depth -= 1
                if depth == 0 {
                    // Quoted paths inside replacement fields are also direct references.
                    if expression.contains("tests") { result.formUnion(PythonFacts(expression).directories) }
                    expression.removeAll(keepingCapacity: true)
                } else { expression.append(c) }
            } else {
                if c == "{" { depth += 1 }
                expression.append(c)
            }
        }
        guard depth == 0 else { return ["tests"] }
        record(literal)
        return result
    }

    private static func platformHeader(_ source: String) -> String? {
        // Match test_platform.swift's first two lines, including a shebang
        // terminated by a separator that Python's lexer doesn't count as LF.
        guard source.hasPrefix("#") else { return nil }
        let lines = source.split(maxSplits: 2, omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let i = lines.first?.hasPrefix("#!") == true ? 1 : 0
        let prefix = "# mgt-test:"
        guard lines.indices.contains(i), lines[i].hasPrefix(prefix) else { return nil }
        let values = lines[i].dropFirst(prefix.count).split(whereSeparator: \.isWhitespace)
        guard [1, 3].contains(values.count), ["macos", "both"].contains(values[0]),
              values.dropFirst().allSatisfy({
                  $0.range(of: #"\A[A-Za-z0-9_.-]+\z"#, options: .regularExpression) != nil
              }) else { return "both" }
        return String(values[0])
    }

    private static func assignments(_ tokens: [PythonToken]) -> [Int] {
        tokens.indices.filter { tokens[$0].depth == 0 && tokens[$0].symbol == "=" }
    }

    private static func hasUnfinishedAssignment(_ statement: PythonStatement) -> Bool {
        // We need evidence of Linux-only at both revisions before skipping a
        // Mac run. A source ending at an assignment operator is not evidence.
        guard let last = statement.tokens.last, let symbol = last.symbol else { return false }
        return ["=", ":=", "+=", "-=", "*=", "/=", "%=", "&=", "^=", "|=", "**=", "//=", "<<=", ">>="].contains(symbol)
    }

    private static func unwrapParentheses(_ tokens: ArraySlice<PythonToken>) -> ArraySlice<PythonToken> {
        var tokens = tokens
        while let first = tokens.first, let last = tokens.last,
              first.symbol == "(", last.symbol == ")", last.depth == first.depth + 1,
              tokens.count > 2, tokens.dropFirst().dropLast().allSatisfy({ $0.depth > first.depth }) {
            tokens = tokens.dropFirst().dropLast()
        }
        return tokens
    }

    private static func legacyPlatform(_ statements: [PythonStatement]) -> String {
        var values: [String] = []
        for statement in statements where statement.topLevel {
            let tokens = statement.tokens
            let marker = "MGT_PLATFORM"
            guard tokens.contains(where: { $0.name == marker }) else { continue }
            var start = 0
            var count = 0
            for end in assignments(tokens) {
                let target = tokens[start..<end].prefix { $0.symbol != ":" || $0.depth != 0 }
                let name = unwrapParentheses(target)
                if name.count == 1, name.first?.name == marker { count += 1 }
                start = end + 1
            }
            // A marker in an unrecognized top-level form cannot prove Linux.
            guard count > 0 else { return "both" }
            let rhs = unwrapParentheses(tokens[start...])
            guard count == 1, rhs.count == 1, let literal = rhs.first?.literal,
                  ["macos", "both"].contains(literal) else { return "both" }
            values.append(literal)
        }
        return values.isEmpty ? "linux" : values.count == 1 ? values[0] : "both"
    }

    private static func expressionBoundary(_ token: PythonToken, at level: Int) -> Bool {
        if token.depth < level { return true }
        if token.depth != level { return false }
        if let symbol = token.symbol {
            return ["=", ",", ":", ";", "(", "[", "{", "+", "-", "*", "%", "&", "|", "^", "<", ">",
                    "==", "!=", ">=", "<=", "//", "**", ":="].contains(symbol)
        }
        if let name = token.name { return ["return", "yield", "and", "or", "if", "else", "for", "in", "lambda"].contains(name) }
        return false
    }

    private static func pathHasDirectory(_ prefix: ArraySlice<PythonToken>, level: Int, wholeExpression: Bool = false) -> Bool {
        var tokens = prefix
        // A terminal named subscript can be a right operand of an earlier
        // division, e.g. ROOT / "Modules" / selected["id"].
        while tokens.last?.symbol == "]", tokens.last?.depth == level + 1,
              let open = tokens.lastIndex(where: { $0.symbol == "[" && $0.depth == level }),
              open > tokens.startIndex, tokens[open - 1].name != nil {
            tokens = tokens[..<open]
        }
        guard let end = tokens.last, end.depth == level,
              end.literal != nil || end.name != nil else { return false }
        let segment = Array(tokens.reversed().prefix { !expressionBoundary($0, at: level) }.reversed())
        if wholeExpression && segment.count != tokens.count { return false }
        var literals: [String] = []
        for i in segment.indices where segment[i].symbol == "/" && segment[i].depth == level {
            guard i > 0, i + 1 < segment.count else { return false }
            if let literal = segment[i + 1].literal, segment[i + 1].depth == level {
                // A string followed by an operation (e.g. .join or subscript)
                // is not a literal named path operand.
                guard i + 2 == segment.count || segment[i + 2].symbol == "/" else { return false }
                literals.append(literal)
            } else if segment[i + 1].name == nil { return false }
        }
        return !literals.isEmpty && !literals.contains { $0.contains("..") }
    }
}

private struct PythonToken {
    enum Kind {
        case name(String), string(String), interpolated(String), symbol(String), index(Int), other
    }
    let kind: Kind
    let line: Int
    let endLine: Int
    let column: Int
    let depth: Int
    var symbol: String? { if case let .symbol(value) = kind { return value }; return nil }
    var name: String? { if case let .name(value) = kind { return value }; return nil }
    var literal: String? { if case let .string(value) = kind { return value }; return nil }
}

private struct PythonStatement {
    let tokens: [PythonToken]
    let topLevel: Bool
}

private struct PythonSourceReader {
    let bytes: [UInt8]
    var offset = 0
    var line = 0
    var lineStart = 0
    var brackets = [UInt8]()
    var uncertain = false
    static let prefixes: Set<String> = ["r", "u", "f", "fr", "rf", "b", "br", "rb", "t", "tr", "rt"]

    init(_ normalizedSource: String) {
        bytes = Array(normalizedSource.utf8)
    }

    func byte(_ delta: Int = 0) -> UInt8? {
        let index = offset + delta
        return index < bytes.count ? bytes[index] : nil
    }

    func nameStart(_ c: UInt8) -> Bool { (65...90).contains(c) || (97...122).contains(c) || c == 95 || c >= 128 }
    func digit(_ c: UInt8) -> Bool { (48...57).contains(c) }
    mutating func newline() { offset += 1; line += 1; lineStart = offset }

    mutating func statements() -> [PythonStatement] {
        var result = [PythonStatement](), tokens = [PythonToken](), top = false, physicalTop = false
        func flush() {
            if !tokens.isEmpty { result.append(.init(tokens: tokens, topLevel: top)); tokens.removeAll(keepingCapacity: true) }
        }
        while let c = byte(), !uncertain {
            if c == 10 {
                if brackets.isEmpty { flush(); physicalTop = false }
                newline()
                continue
            }
            if c == 32 || c == 9 || c == 12 { offset += 1; continue }
            if c == 35 { // comment
                while let c = byte(), c != 10 { offset += 1 }
                continue
            }
            if c == 92 && byte(1) == 10 { offset += 1; newline(); continue }
            if c == 59 && brackets.isEmpty { flush(); offset += 1; continue }
            if tokens.isEmpty {
                top = offset == lineStart || physicalTop
                physicalTop = top
            }
            let start = offset, startLine = line, column = offset - lineStart, level = brackets.count
            let kind: PythonToken.Kind
            if c == 34 || c == 39 {
                kind = stringLiteral(prefix: "")
            } else if nameStart(c) {
                offset += 1
                while let next = byte(), nameStart(next) || digit(next) { offset += 1 }
                let name = String(decoding: bytes[start..<offset], as: UTF8.self)
                if Self.prefixes.contains(name.lowercased()), byte() == 34 || byte() == 39 {
                    kind = stringLiteral(prefix: name.lowercased())
                } else { kind = .name(name) }
            } else if digit(c) {
                offset += 1
                while let next = byte(), nameStart(next) || digit(next) || next == 46 { offset += 1 }
                if tokens.last?.symbol == "[", let index = Int(String(decoding: bytes[start..<offset], as: UTF8.self)) {
                    kind = .index(index)
                } else { kind = .other }
            } else {
                offset += 1
                var symbol = String(UnicodeScalar(c))
                if let next = byte(), next == 61 && [33, 42, 43, 45, 47, 60, 61, 62, 58, 37, 38, 94, 124].contains(c)
                    || next == c && [42, 47, 60, 62].contains(c) {
                    symbol.append(String(UnicodeScalar(next)))
                    offset += 1
                }
                kind = .symbol(symbol)
                switch c {
                case 40: brackets.append(41)
                case 91: brackets.append(93)
                case 123: brackets.append(125)
                case 41, 93, 125:
                    if brackets.popLast() != c { uncertain = true }
                default: break
                }
            }
            let token = PythonToken(kind: kind, line: startLine, endLine: line, column: column, depth: level)
            if let current = token.literal, let previous = tokens.last, let left = previous.literal, previous.depth == level {
                tokens[tokens.count - 1] = .init(kind: .string(left + current), line: previous.line, endLine: line,
                                                column: previous.column, depth: level)
            } else { tokens.append(token) }
        }
        if !brackets.isEmpty { uncertain = true }
        flush()
        return result
    }

    private mutating func stringLiteral(prefix: String) -> PythonToken.Kind {
        guard let quote = byte() else { uncertain = true; return .other }
        let triple = byte(1) == quote && byte(2) == quote
        offset += triple ? 3 : 1
        let start = offset
        while let c = byte() {
            if c == quote, !triple || (byte(1) == quote && byte(2) == quote) {
                let raw = String(decoding: bytes[start..<offset], as: UTF8.self)
                offset += triple ? 3 : 1
                if prefix.contains("b") { return .other }
                if prefix.contains("f") || prefix.contains("t") { return .interpolated(raw) }
                if prefix.contains("r") { return .string(raw) }
                if let decoded = Self.decode(raw) { return .string(decoded) }
                uncertain = true
                return .other
            }
            if c == 92 {
                offset += 1
                if byte() == 10 { newline() }
                else if byte() != nil { offset += 1 }
            } else if c == 10 {
                if !triple { break }
                newline()
            } else { offset += 1 }
        }
        uncertain = true
        return .other
    }

    static func decode(_ raw: String) -> String? {
        guard raw.contains("\\") else { return raw }
        var result = String.UnicodeScalarView()
        let scalars = Array(raw.unicodeScalars)
        var i = 0
        while i < scalars.count {
            let c = scalars[i]
            i += 1
            guard c == "\\" else { result.append(c); continue }
            guard i < scalars.count else { return nil }
            let next = scalars[i]
            i += 1
            switch next {
            case "\\", "\"","'": result.append(next)
            case "\n": break
            case "n": result.append("\n")
            case "r": result.append("\r")
            case "t": result.append("\t")
            case "a": result.append("\u{7}")
            case "b": result.append("\u{8}")
            case "f": result.append("\u{c}")
            case "v": result.append("\u{b}")
            case "x", "u", "U":
                let length = next == "x" ? 2 : next == "u" ? 4 : 8
                guard i + length <= scalars.count,
                      let value = UInt32(String(String.UnicodeScalarView(scalars[i..<i + length])), radix: 16) else { return nil }
                if (0xd800...0xdfff).contains(value) { result.append("\u{fffd}") }
                else if let scalar = UnicodeScalar(value) { result.append(scalar) }
                else { return nil }
                i += length
            case "0"..."7":
                var digits = String(next)
                while i < scalars.count, digits.count < 3, ("0"..."7").contains(scalars[i]) {
                    digits.unicodeScalars.append(scalars[i]); i += 1
                }
                guard let value = UInt32(digits, radix: 8), let scalar = UnicodeScalar(value) else { return nil }
                result.append(scalar)
            case "N": return nil
            default: result.append("\\"); result.append(next)
            }
        }
        return String(result)
    }
}
