import Foundation

extension Router {
    func testEntrypoint(_ path: String) -> Bool {
        if Self.coreTest(path) { return true }
        let p = path.components(separatedBy: "/")
        return owner(path) != nil && p.count == 4 && p[2] == "tests" && p[3].hasPrefix("test_") && p[3].hasSuffix(".py")
    }

    func mountedOwners(_ path: String) -> Set<String> {
        if compatibilityOnlyInput(path) { return [] }
        if reverseCompatibilityInput(path) { return modules }
        if path == "tests/stage5_pack_parity.py" || path.hasPrefix("tests/fixtures/swift/pack_parity/") {
            return modules
        }
        if let id = owner(path), path.hasPrefix("Modules/\(id)/tests/pack_parity/") { return [id] }
        return []
    }

    func testInput(_ path: String) -> Bool {
        if path.hasPrefix("tests/") { return true }
        guard let id = owner(path) else { return false }
        return path.hasPrefix("Modules/\(id)/tests/")
    }

    func mountedConsumers(_ paths: [String]) throws -> Set<String> {
        var pending = paths.filter { testInput($0) && !$0.hasSuffix(".md") && !nativePreviewOnlyPath($0) }
        var packs = Set<String>(), seen = Set<String>()
        while let path = pending.popLast() {
            guard seen.insert(path).inserted else { continue }
            // The mounted harness is a terminal consumer. Its entrypoint name
            // (e.g. prepare.py) is not a dependency of unrelated test suites.
            let direct = mountedOwners(path)
            if !direct.isEmpty { packs.formUnion(direct); continue }
            let index = try sourceIndex.get()
            guard let consumers = index.testConsumers(path) else {
                // An implicit input can reach every mounted entry in its tree.
                for entry in index.entries where owner(path) == nil || owner(entry.path) == owner(path) {
                    packs.formUnion(mountedOwners(entry.path))
                }
                continue
            }
            pending.append(contentsOf: consumers)
        }
        return packs
    }

    func facts(base: String, paths: [String], macos: Bool) -> RoutingFacts {
        let candidates = macos ? paths.filter { testEntrypoint($0) && !buildInput($0) } : []
        // A Core App-only input no longer selects all module tests. Still
        // trace any mixed shared fixture to its actual consuming modules.
        let relevant = paths.filter { !nativePreviewOnlyPath($0) && !coreAppInput($0) && !compatibilityOnlyInput($0) && !reverseCompatibilityInput($0) }
        let shared = relevant.filter { $0.hasPrefix("tests/") && !Self.coreTest($0) }
        // Top-level tests are importable by other owners just like Pack tests.
        // Their own owner is selected by classify; follow the other consumers here.
        let inputs = relevant.filter { testInput($0) && mountedOwners($0).isEmpty }
        guard !candidates.isEmpty || !inputs.isEmpty || !shared.isEmpty else { return .empty }
        do {
            let index = try sourceIndex.get()
            let analysis = try index.macosImpacts(base: base, candidates: candidates)
            let extra = index.testConsumerScopes(inputs.filter { !analysis.excluded.contains($0) }, macos: macos)
            let uses = analysis.unknown == nil
                ? index.sharedImpacts(shared, macos: macos) : (nil, nil)
            return RoutingFacts(excluded: analysis.excluded.sorted(), extraScopes: analysis.extra.union(extra).sorted(),
                                macosUncertainty: analysis.unknown, sharedScopes: uses.0?.sorted(),
                                sharedUncertainty: uses.1, scopeError: nil)
        } catch {
            return RoutingFacts(excluded: [], extraScopes: [], macosUncertainty: nil, sharedScopes: nil,
                                sharedUncertainty: nil, scopeError: String(describing: error))
        }
    }
}

final class SourceIndex {
    final class Entry {
        let path: String
        private var text: String
        let directories: Set<String>
        let platform: String
        private var didFold = false

        init(path: String, text: String, directories: Set<String>, platform: String) {
            self.path = path
            self.text = text
            self.directories = directories
            self.platform = platform
        }

        // A Pack-local query searches just the test inputs. Fold each blob
        // only when needed, retaining one copy across both platform plans.
        var folded: String {
            if !didFold {
                text = text.lowercased()
                didFold = true
            }
            return text
        }

        // The path grammar admits only ASCII stems, and the index excludes
        // NUL-containing blobs. Avoid Unicode substring search on every byte
        // of every file for every transitive input. The boundary regex still
        // decides whether a candidate is an actual reference.
        func contains(_ stem: String) -> Bool {
            folded.withCString { strstr($0, stem) != nil }
        }
    }

    private var consumers: [String: [String]] = [:]
    // Helpers without "tests" cannot refer to a shared test directory.
    // Resolve their sibling scans only when following a Pack test.
    private var packHelpers = [String: String]()
    private lazy var helperReaders: [String: Set<String>] = {
        var readers = [String: Set<String>]()
        for (path, source) in packHelpers {
            for directory in PythonFacts(source, path: path).directories {
                readers[directory, default: []].insert(path)
            }
        }
        return readers
    }()
    unowned let router: Router
    let entries: [Entry]
    static let implicit: Set<String> = ["__init__.py", "__main__.py", "conftest.py", "sitecustomize.py", "usercustomize.py"]
    static let pathPart = try! NSRegularExpression(pattern: #"\A[A-Za-z0-9_-]+\z"#)
    static let testsPath = try! NSRegularExpression(pattern:
        #"["'](?:\.{1,2}/)*(tests(?:/[A-Za-z0-9_.-]+)*)/?["']|(?<![A-Za-z0-9_./-])(?:\.{1,2}/)*(tests(?:/[A-Za-z0-9_.-]+)+)"#)

    init(router: Router) throws {
        self.router = router
        let rows = try router.git("ls-tree", "-r", "-z", "--full-tree", "HEAD").split(separator: "\0")
        let keys: [(path: String, object: String, regular: Bool)] = try rows.compactMap { row in
            let parts = row.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2 else { throw RoutingFailure("malformed git tree") }
            let fields = parts[0].split(separator: " ")
            let path = String(parts[1])
            guard fields.count == 3 else { throw RoutingFailure("malformed git tree at \(path)") }
            guard fields[1] == "blob" else { throw RoutingFailure("\(fields[1]) at \(path) cannot be searched") }
            // Markdown cannot load test inputs; no need to inflate its blobs.
            if path.hasSuffix(".md") { return nil }
            return (path, String(fields[2]), fields[0] == "100644" || fields[0] == "100755")
        }
        let request = Data(keys.map { $0.object + "\n" }.joined().utf8)
        let data = try router.command(["git", "cat-file", "--batch"], input: request)
        var offset = data.startIndex
        let nul = Data([0])
        var entries: [Entry] = []
        for (path, object, regular) in keys {
            guard offset < data.endIndex, let end = data[offset...].firstIndex(of: 10) else {
                throw RoutingFailure("missing git blob at \(path)")
            }
            let header = String(decoding: data[offset..<end], as: UTF8.self).split(separator: " ")
            guard header.count == 3, header[0] == object, header[1] == "blob",
                  let size = Int(header[2]), size >= 0, size < data.endIndex - end - 1,
                  data[end + size + 1] == 10 else {
                throw RoutingFailure("malformed git blob at \(path)")
            }
            let content = data[(end + 1)..<(end + size + 1)]
            offset = end + size + 2
            if content.range(of: nul) != nil { continue }
            var text = String(decoding: content, as: UTF8.self)
            if path == "Package.swift" {
                // Core already owns the ReferenceTests XCTest suite. Its SwiftPM
                // registration isn't another consumer of every test source.
                // Preserve any other use, including one in this same manifest.
                text = text.replacingOccurrences(
                    of: #"(\.testTarget\(\s*name:\s*"ReferenceTests"\s*,\s*dependencies:\s*\[[^\[\]()]*\]\s*,\s*path:\s*)"tests/[A-Za-z0-9_-]+"(?=\s*[,)])"#,
                    with: "$1\"\"", options: .regularExpression)
            }
            let inspect = path.hasPrefix("tests/") || path.hasPrefix("Modules/")
            let python = inspect && path.hasSuffix(".py") && (text.contains("tests") || router.testEntrypoint(path))
                ? PythonFacts(text, path: path) : nil
            if inspect && python == nil && path.hasSuffix(".py") && text.contains("__file__") {
                packHelpers[path] = text
            }
            let directories = !inspect ? [] : path.hasSuffix(".py") ? (python?.directories ?? []) : Self.nonPythonDirectories(text)
            // A symlink blob contains a path, not the target's platform declaration.
            let platform = regular && router.testEntrypoint(path) ? (python?.platform ?? "both") : "both"
            entries.append(.init(path: path, text: text, directories: directories, platform: platform))
        }
        guard offset == data.endIndex else { throw RoutingFailure("unexpected git batch content") }
        self.entries = entries
    }

    private static func nonPythonDirectories(_ text: String) -> Set<String> {
        // Every match either descends through tests/ or quotes the directory
        // directly or after ./ or ../. Skip catalog prose such as "contests".
        // SourceIndex already rejected NUL-containing blobs.
        guard text.withCString({ bytes in
            strstr(bytes, "tests/") != nil || strstr(bytes, "\"tests") != nil ||
            strstr(bytes, "'tests") != nil || strstr(bytes, "/tests") != nil
        }) else { return [] }
        return Set(testsPath.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            for i in 1...2 {
                if let range = Range(match.range(at: i), in: text) { return PythonFacts.sharedDirectory(String(text[range])) }
            }
            return nil
        })
    }

    private func query(_ path: String) -> (String, [String], NSRegularExpression)? {
        var parts = path.components(separatedBy: "/")
        let name = parts.removeLast(), stem = name.components(separatedBy: ".")[0]
        guard !Self.implicit.contains(name), !name.hasSuffix(".pth"),
              (parts + [stem]).allSatisfy({ Self.matches(Self.pathPart, $0) }) else { return nil }
        let term = NSRegularExpression.escapedPattern(for: stem)
        let word = try! NSRegularExpression(pattern: "(?<![A-Za-z0-9_])\(term)(?![A-Za-z0-9_])", options: .caseInsensitive)
        return (stem.lowercased(), parts, word)
    }

    private static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private func directoryPatterns(_ parts: [String]) -> [(String, NSRegularExpression)] {
        guard parts.count > 1 else { return [] }
        return (1..<parts.count).map { i in
            let parent = NSRegularExpression.escapedPattern(for: parts[i - 1])
            let child = NSRegularExpression.escapedPattern(for: parts[i])
            let regex = try! NSRegularExpression(pattern:
                "(?<![A-Za-z0-9_])\(parent)[^A-Za-z0-9_\\n]{1,8}\(child)(?![A-Za-z0-9_]|/[A-Za-z0-9_.-])",
                options: .caseInsensitive)
            return (parts[i].lowercased(), regex)
        }
    }

    func testConsumers(_ path: String) -> [String]? {
        if let cached = consumers[path] { return cached }
        guard let (stem, parts, pattern) = query(path) else { return nil }
        let helpers = packReaders(parts)
        let result: [String] = entries.compactMap { entry in
            guard entry.path != path, router.testInput(entry.path) else { return nil }
            if helpers.contains(entry.path) || entry.directories.contains(where: { path.hasPrefix($0 + "/") }) { return entry.path }
            guard entry.contains(stem), Self.matches(pattern, entry.folded) else { return nil }
            return entry.path
        }
        consumers[path] = result
        return result
    }

    private func packReaders(_ parts: [String]) -> Set<String> {
        guard parts.count == 3, parts[0] == "Modules", parts[2] == "tests" else { return [] }
        let readers = helperReaders[parts.joined(separator: "/")] ?? []
        return readers.union(helperReaders["Modules"] ?? [])
    }

    func testConsumerScopes(_ paths: [String], macos: Bool) -> Set<String> {
        var pending = paths, seen = Set<String>(), scopes = Set<String>()
        while let path = pending.popLast() {
            guard seen.insert(path).inserted, router.mountedOwners(path).isEmpty else { continue }
            for consumer in testConsumers(path) ?? [] {
                if !router.mountedOwners(consumer).isEmpty || router.testEntrypoint(consumer) {
                    let platform = entries.first { $0.path == consumer }?.platform
                    if platform != (macos ? "linux" : "macos") {
                        scopes.insert(router.owner(consumer) ?? Router.testOwner(consumer))
                    }
                }
                pending.append(consumer)
            }
        }
        return scopes
    }

    func sharedImpacts(_ paths: [String], macos: Bool) -> (Set<String>?, String?) {
        guard !paths.isEmpty else { return (nil, nil) }
        var scopes: Set<String> = ["core"], pending = paths, seen = Set<String>()
        while let path = pending.popLast() {
            guard seen.insert(path).inserted else { continue }
            guard let (stem, parents, pattern) = query(path) else { return (nil, "\(path) may be loaded without being named") }
            let nested = directoryPatterns(parents)
            for entry in entries where entry.path != path {
                let inspect = entry.path.hasSuffix(".py") && (entry.path.hasPrefix("tests/") || entry.path.hasPrefix("Modules/"))
                let searched = inspect ? nested.dropFirst() : nested[...]
                guard (entry.contains(stem) && Self.matches(pattern, entry.folded)) ||
                    searched.contains(where: { entry.contains($0.0) && Self.matches($0.1, entry.folded) }) ||
                    entry.directories.contains(where: { path.hasPrefix($0 + "/") }) else { continue }
                if let owner = router.owner(entry.path) { scopes.insert(owner) }
                else if entry.path.hasPrefix("tests/") {
                    // Core already runs for a shared input. A portable shared
                    // test can still export helpers to a Mac or module test.
                    let owner = Router.testOwner(entry.path)
                    if Router.coreTest(entry.path), !macos || owner == "core" || entry.platform != "linux" {
                        scopes.insert(owner)
                    } else { pending.append(entry.path) }
                } else { return (nil, "\(entry.path) refers to \(path)") }
            }
        }
        return (scopes, nil)
    }

    private enum HistoricalTest {
        case other
        case regular(String)
    }

    private func historicalTree(_ ref: String, candidates: Set<String>) throws -> [String: HistoricalTest] {
        // Include trees as well as blobs: a candidate path may have been a
        // directory at the base. A missing path and a non-regular entry are
        // deliberately different. A full literal tree read cannot expand a
        // candidate containing Git pathspec metacharacters.
        let data = try router.command(["git", "ls-tree", "-r", "-t", "-z", "--full-tree", ref])
        var result: [String: HistoricalTest] = [:]
        for row in data.split(separator: 0) {
            guard let tab = row.firstIndex(of: 9),
                  let path = String(bytes: row[row.index(after: tab)...], encoding: .utf8),
                  candidates.contains(path) else { continue }
            let fields = String(decoding: row[..<tab], as: UTF8.self).split(separator: " ")
            guard fields.count == 3, fields[1] == "blob", ["100644", "100755"].contains(fields[0]),
                  result[path] == nil else {
                result[path] = .other
                continue
            }
            result[path] = .regular(String(fields[2]))
        }
        return result
    }

    private func nonliteralHistoricalLinux(_ path: String, ref: String) throws -> Bool {
        let content = try router.git("ls-tree", "-z", ref, "--", path).split(separator: "\0")
        if content.isEmpty { return true }
        guard content.count == 1, let metadata = content[0].split(separator: "\t", maxSplits: 1).first else { return false }
        let fields = metadata.split(separator: " ")
        guard fields.count == 3, fields[1] == "blob", ["100644", "100755"].contains(fields[0]) else { return false }
        return PythonFacts.platform(try router.git("show", "\(ref):\(path)")) == "linux"
    }

    private func historicalBlobs(_ objects: Set<String>) throws -> [String: Data] {
        let ordered = objects.sorted()
        guard !ordered.isEmpty else { return [:] }
        let input = Data(ordered.map { $0 + "\n" }.joined().utf8)
        let data = try router.command(["git", "cat-file", "--batch"], input: input)
        var offset = data.startIndex
        var result: [String: Data] = [:]
        for object in ordered {
            guard offset < data.endIndex, let end = data[offset...].firstIndex(of: 10) else {
                throw RoutingFailure("missing git blob at \(object)")
            }
            let header = String(decoding: data[offset..<end], as: UTF8.self).split(separator: " ")
            guard header.count == 3, header[0] == object, header[1] == "blob",
                  let size = Int(header[2]), size >= 0, size < data.endIndex - end - 1,
                  data[end + size + 1] == 10 else {
                throw RoutingFailure("malformed git blob at \(object)")
            }
            result[object] = data[(end + 1)..<(end + size + 1)]
            offset = end + size + 2
        }
        guard offset == data.endIndex else { throw RoutingFailure("unexpected git batch content") }
        return result
    }

    func macosImpacts(base: String, candidates: [String]) throws -> (excluded: Set<String>, extra: Set<String>, unknown: String?) {
        guard !candidates.isEmpty else { return ([], [], nil) }
        let baseSHA = try router.git("rev-parse", "--verify", "--end-of-options", "\(base)^{commit}")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // Preserve the original per-path Git query for unusual spellings;
        // batching is confined to ordinary paths without Git syntax.
        let paths = Set(candidates.filter { path in
            path.utf8.allSatisfy { byte in
                (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte)
                    || [45, 46, 47, 95].contains(byte)
            }
        })
        let previous = try historicalTree(baseSHA, candidates: paths)
        let present = try historicalTree("HEAD", candidates: paths)
        let objects = Set((Array(previous.values) + Array(present.values)).compactMap {
            if case let .regular(object) = $0 { return object }
            return nil
        })
        let blobs = try historicalBlobs(objects)
        var platform: [String: String] = [:]
        func historicalLinux(_ entry: HistoricalTest?) throws -> Bool {
            guard let entry else { return true }
            guard case let .regular(object) = entry else { return false }
            if let known = platform[object] { return known == "linux" }
            guard let bytes = blobs[object], let text = String(data: bytes, encoding: .utf8) else {
                throw RoutingFailure("invalid UTF-8 in git output")
            }
            let result = PythonFacts.platform(text)
            platform[object] = result
            return result == "linux"
        }
        var excluded = Set<String>(), extra = Set<String>()
        for candidate in candidates {
            if paths.contains(candidate) {
                guard try historicalLinux(previous[candidate]),
                      try historicalLinux(present[candidate]) else { continue }
            } else {
                guard try nonliteralHistoricalLinux(candidate, ref: baseSHA),
                      try nonliteralHistoricalLinux(candidate, ref: "HEAD") else { continue }
            }
            var pending = [candidate], seen = Set<String>(), excludedCandidate = true, consumers = Set<String>()
            while let path = pending.popLast() {
                guard seen.insert(path).inserted else { continue }
                guard let (stem, parts, pattern) = query(path) else { return ([], [], "\(path) may be loaded without being named") }
                let helpers = packReaders(parts)
                for entry in entries where entry.path != path {
                    let named = entry.contains(stem) && Self.matches(pattern, entry.folded)
                    let directory = entry.directories.contains { path.hasPrefix($0 + "/") }
                    guard named || directory || helpers.contains(entry.path) else { continue }
                    if !router.mountedOwners(entry.path).isEmpty {
                        excludedCandidate = false
                        consumers.insert(router.owner(entry.path) ?? Router.testOwner(entry.path))
                    } else if router.testEntrypoint(entry.path) {
                        if entry.platform == "linux" { pending.append(entry.path) }
                        else {
                            excludedCandidate = false
                            consumers.insert(router.owner(entry.path) ?? Router.testOwner(entry.path))
                        }
                    } else if router.testInput(entry.path) {
                        pending.append(entry.path)
                    } else if let owner = router.owner(entry.path) {
                        // A module tool or resource can require its own tests
                        // without making ownership of the entire tree unknown.
                        excludedCandidate = false
                        consumers.insert(owner)
                    } else { return ([], [], "\(entry.path) refers to \(path)") }
                }
            }
            if excludedCandidate { excluded.insert(candidate) }
            else { extra.formUnion(consumers) }
        }
        return (excluded, extra, nil)
    }
}
