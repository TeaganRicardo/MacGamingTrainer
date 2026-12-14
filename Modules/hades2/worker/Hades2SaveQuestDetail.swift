import Foundation

/// A deliberate Detail captures the selected source bytes anew. Unlike a
/// reward proof this capture admits partial evidence and cannot authorize edits.
private struct QuestEvidence {
    private struct Definition {
        let file: String
        let line: Int
        let body: String

        // This first read path covers literal inheritance without condition
        // trees. Never present unsupported requirements as an empty list.
        func parents() throws -> [String] {
            let words = Hades2SaveSources.words(body)
            var depth = 0, result = [String]()
            for i in words.indices {
                if words[i] == "{" { depth += 1 }
                if words[i] == "}" { depth -= 1 }
                guard depth == 1, i + 1 < words.count, words[i + 1] == "=" else { continue }
                // A bracketed key is still an authored field. This reader only
                // follows bare InheritFrom identifiers with literal lists.
                let bracketed = words[i] == "]" && i >= 2 && words[i - 2] == "["
                    && ["'", "\""].contains(words[i - 1].prefix(1))
                let key = bracketed ? String(words[i - 1].dropFirst().dropLast()) : words[i]
                switch key {
                case "UnlockGameStateRequirements", "CompleteGameStateRequirements", "SetupEvents":
                    throw Hades2SaveAdvanced.invalid
                case "InheritFrom":
                    guard !bracketed, i + 2 < words.count, words[i + 2] == "{" else {
                        throw Hades2SaveAdvanced.invalid
                    }
                    result = try words.dropFirst(i + 3).prefix { $0 != "}" }.compactMap { item in
                        if item == "," || item == ";" { return nil }
                        guard item.wholeMatch(of: #/"[A-Za-z_][A-Za-z0-9_]*"/#) != nil else {
                            throw Hades2SaveAdvanced.invalid
                        }
                        return String(item.dropFirst().dropLast())
                    }
                default: break
                }
            }
            return result
        }
    }

    private var roots = [String]()
    private var inputs = [String]()
    private var errors = [SaveObject]()
    private var reset: String?
    private var quests = [String: [Definition]]()
    private let expected: String

    // Use the same compact ASCII JSON tokens as Python's source manifest.
    private func quote(_ text: String) -> String { Hades2SaveAdvanced.Key.text(text).identity }

    // Match pathlib's component order without Swift's canonical equivalence.
    private static func sourceOrder(_ lhs: String, _ rhs: String) -> Bool {
        lhs.utf8.split(separator: 47).lexicographicallyPrecedes(rhs.utf8.split(separator: 47)) {
            $0.lexicographicallyPrecedes($1)
        }
    }

    init(installation: Hades2Installation, expected: String) {
        self.expected = expected
        guard case let .selected(game, _) = installation, let (scripts, text) = Hades2SaveSources.roots(game) else { return }
        roots = [scripts, text].map(\.savePhysicalPath)
        let fs = FileManager.default
        let names = (try? fs.contentsOfDirectory(atPath: scripts.path)) ?? []
        for name in names.sorted(by: Self.sourceOrder) where name.hasSuffix(".lua") && !name.hasPrefix("._") {
            capture("Scripts", name, scripts)
        }
        for language in ["en", "zh-CN"] {
            let folder = text.appendingPathComponent(language)
            guard let files = fs.enumerator(atPath: folder.path) else { continue }
            let paths = files.compactMap { $0 as? String }.filter {
                $0.hasSuffix(".sjson") && !($0 as NSString).lastPathComponent.hasPrefix("._")
            }.sorted(by: Self.sourceOrder)
            for path in paths { capture(language, path, folder) }
        }
        if reset != expected { quests.removeAll() }
    }

    private mutating func capture(_ owner: String, _ name: String, _ folder: URL) {
        let data = FileManager.default.contents(atPath: folder.appendingPathComponent(name).path)
        let digest = data.map(saveHash)
        inputs.append("[\(quote(owner)),\(quote(name)),\(digest.map(quote) ?? "null")]")
        if owner == "Scripts", name == "StoryResetData.lua" { reset = digest }
        guard let data, let raw = String(data: data, encoding: .utf8) else {
            errors.append(["input": owner + "/" + name, "reason": data == nil ? "unreadable" : "invalidEncoding"])
            return
        }
        guard owner == "Scripts", raw.contains("QuestData") else { return }
        let script = raw.hasPrefix("\u{feff}") ? String(raw.dropFirst()) : raw
        let breaks = script.utf16.enumerated().compactMap { $0.element == 10 ? $0.offset : nil }
        Hades2SaveSources.scan(script) { table, id, body, offset in
            guard table == "QuestData" else { return }
            let line = 1 + breaks.prefix { $0 < offset }.count
            quests[id, default: []].append(Definition(file: name, line: line, body: body))
        }
    }

    func detail(_ name: String, file: Hades2SaveDocument, title: String, language: String) throws -> SaveObject {
        var status = "unknown", known = quests[name] != nil
        let state = try? file.gameState()
        do {
            if let statuses = try state?.child("QuestStatus"), case .table = statuses {
                known = known || Hades2SaveQuest.observed(statuses).contains(name)
                switch try statuses.child(name) {
                case nil, .null: status = "absent"
                case .string(let bytes):
                    let value = String(decoding: bytes, as: UTF8.self)
                    if ["Unlocked", "Complete", "CashedOut"].contains(value) { status = value }
                default: break
                }
            }
        } catch Hades2SaveDocument.Lookup.ambiguous { status = "ambiguous" }
        guard known else { throw Hades2SaveAdvanced.invalid }

        var definitions = [SaveObject](), unresolved = [String]()
        var visited = Set<String>(), active = Set<String>()
        func collect(_ id: String) throws {
            if active.contains(id) { unresolved.append(id); return }
            guard visited.insert(id).inserted else { return }
            guard let records = quests[id], records.count == 1 else { unresolved.append(id); return }
            let source = records[0]
            definitions.append(["file": source.file, "line": source.line, "partner": false, "requirements": [], "cueIDs": []])
            active.insert(id)
            for parent in try source.parents() { try collect(parent) }
            active.remove(id)
        }
        try collect(name)
        let manifest = #"{"roots":[\#(roots.map(quote).joined(separator: ","))],"inputs":[\#(inputs.joined(separator: ","))]}"#
        let verification = reset == expected ? "matched" : (reset == nil ? "missing" : "mismatch")
        let provenance: SaveObject = [
            "roots": roots, "storyResetSHA256": reset as Any? ?? NSNull(), "expectedStoryResetSHA256": expected,
            "storyResetVerification": verification, "buildVerification": "unverified",
            "limitation": "The complete installed script/localization set has no supported-build digest manifest.",
        ]
        return [
            "scene": "quest:" + name, "status": status, "sourceStatus": verification == "matched" ? "available" : verification,
            "sourceIdentity": saveHash(Data(manifest.utf8)), "sourceProvenance": provenance, "sourceErrors": errors,
            "reason": language == "zh-CN" ? "此项展示原生条件和调查结果；保存字段在同一任务下单独编辑。"
                : "Shows authored conditions and investigation results; edit saved fields on this quest.",
            "blockReasonCode": unresolved.isEmpty ? "questContextReadOnly" : "questSourceUnresolved",
            "canStage": false, "stageID": "", "character": title, "definitions": definitions,
            "sourceResolution": unresolved.isEmpty ? "resolved" : "unresolved", "unresolvedOwners": unresolved,
            "lines": [], "futureEligibility": "unknown", "language": language,
        ]
    }
}

extension Hades2SaveCodec {
    func questDetail(_ id: String, file: Hades2SaveDocument, language: String) throws -> SaveObject {
        let name = String(id.dropFirst("investigate:quest:".count))
        guard Self.questIDs.contains(where: { $0.utf8.elementsEqual(name.utf8) }) else { throw Hades2SaveAdvanced.invalid }
        guard let expected = storyHash else {
            throw WorkerFailure("invalid_request", "hades2.saveEditor.error.evidenceUnavailable")
        }
        let title = text?.locationName(name, language) ?? (language == "zh-CN" ? "任务 · " : "Quest · ") + name
        return try QuestEvidence(installation: installation, expected: expected)
            .detail(name, file: file, title: title, language: language)
    }
}
