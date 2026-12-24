import Foundation

/// The search index follows the selected input names and their filesystem identities.
private struct InvestigationInputs: Equatable {
    struct Member: Equatable {
        let owner, name: String
        let url: URL
        let stamp: Hades2InstalledSourceStamp?
        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.owner == rhs.owner && lhs.name.utf8.elementsEqual(rhs.name.utf8)
                && lhs.url == rhs.url && lhs.stamp == rhs.stamp
        }
    }
    var roots = [String]()
    var members = [Member]()

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.roots.elementsEqual(rhs.roots, by: { $0.utf8.elementsEqual($1.utf8) })
            && lhs.members == rhs.members
    }

    // Match pathlib's component order without Swift's canonical equivalence.
    private static func sourceOrder(_ lhs: String, _ rhs: String) -> Bool {
        lhs.utf8.split(separator: 47).lexicographicallyPrecedes(rhs.utf8.split(separator: 47)) {
            $0.lexicographicallyPrecedes($1)
        }
    }

    init(_ installation: Hades2Installation) {
        guard case let .selected(game, _) = installation, let (scripts, text) = Hades2SaveSources.roots(game) else { return }
        roots = [scripts, text].map(\.savePhysicalPath)
        let fs = FileManager.default
        func add(_ owner: String, _ name: String, _ folder: URL) {
            let url = folder.appendingPathComponent(name)
            members.append(Member(owner: owner, name: name, url: url, stamp: Hades2InstalledSourceStamp(url.path)))
        }
        let names = (try? fs.contentsOfDirectory(atPath: scripts.path)) ?? []
        for name in names.sorted(by: Self.sourceOrder) where name.hasSuffix(".lua") && !name.hasPrefix("._") {
            add("Scripts", name, scripts)
        }
        for language in ["en", "zh-CN"] {
            let folder = text.appendingPathComponent(language)
            guard let files = fs.enumerator(atPath: folder.path) else { continue }
            let paths = files.compactMap { $0 as? String }.filter {
                $0.hasSuffix(".sjson") && !($0 as NSString).lastPathComponent.hasPrefix("._")
            }.sorted(by: Self.sourceOrder)
            for path in paths { add(language, path, folder) }
        }
    }
}

/// A deliberate Detail captures the selected source bytes anew. Unlike a
/// reward proof this capture admits partial evidence and cannot authorize edits.
private struct InvestigationEvidence {
    private struct Definition {
        let file: String
        let line: Int
        let body: String

        // Record only the saved fact. Neither PathFalse nor a true value
        // establishes whether the game will allow the quest.
        private func observe(_ path: [String], root: LuaValue) throws -> (String, Any) {
            guard path.first == "GameState" else { return ("unknown", NSNull()) }
            var current: LuaValue? = root
            do {
                for part in path {
                    guard let owner = current, case .table = owner else { return ("unknown", NSNull()) }
                    current = try owner.child(part)
                }
            } catch Hades2SaveDocument.Lookup.ambiguous { return ("ambiguous", NSNull()) }
            guard let current else { return ("absent", NSNull()) }
            switch current {
            case .null: return ("absent", NSNull())
            case .boolean(let flag): return (flag ? "recorded" : "absent", String(flag))
            case .table: return ("recorded", NSNull())
            case .number: return ("recorded", Hades2SaveAdvanced.Key(current).display)
            case .string(let bytes):
                guard let text = String(data: bytes, encoding: .utf8) else { throw Hades2SaveAdvanced.invalid }
                let scalars = text.unicodeScalars
                return ("recorded", scalars.count > 120 ? String(scalars.prefix(120)) + "..." : text)
            }
        }

        private func group(_ title: String, _ children: [SaveObject]) -> SaveObject {
            ["kind": "and", "text": title, "evidence": "unknown", "children": children]
        }

        // Decode literal evidence only. Script calls and dynamic selectors are
        // neither run nor partially represented as a simpler condition.
        private enum Literal {
            case string(String)
            case scalar(String)
            case table([(String, Literal)], [Literal])

            var text: String {
                switch self {
                case .scalar(let value), .string(let value): return value
                case let .table(fields, members):
                    let pairs = fields.map { $0.0 + " = " + $0.1.text }
                    return "{" + (pairs + members.map(\.text)).joined(separator: ", ") + "}"
                }
            }

            static func read(_ rest: inout ArraySlice<String>, depth: Int = 0) throws -> Self {
                guard depth < 64, let token = rest.popFirst() else { throw Hades2SaveAdvanced.invalid }
                if token != "{" {
                    if token.wholeMatch(of: #/"[^"\\]*"/#) != nil {
                        return .string(String(token.dropFirst().dropLast()))
                    }
                    guard token.wholeMatch(of: #/-?\d+(?:\.\d+)?|true|false/#) != nil else {
                        throw Hades2SaveAdvanced.invalid
                    }
                    return .scalar(token)
                }
                var fields = [(String, Literal)](), members = [Literal]()
                var seen = Set<String>()
                while rest.first != "}" {
                    if rest.dropFirst().first == "=" {
                        let key = rest.removeFirst()
                        guard key.wholeMatch(of: #/[A-Za-z_][A-Za-z0-9_]*/#) != nil,
                              seen.insert(key).inserted else { throw Hades2SaveAdvanced.invalid }
                        rest.removeFirst()
                        fields.append((key, try read(&rest, depth: depth + 1)))
                    } else {
                        members.append(try read(&rest, depth: depth + 1))
                    }
                    if rest.first == "," || rest.first == ";" { rest.removeFirst() }
                    else if rest.first != "}" { throw Hades2SaveAdvanced.invalid }
                }
                rest.removeFirst()
                return .table(fields, members)
            }
        }

        private func conditionTree(_ words: ArraySlice<String>, root: LuaValue) throws -> SaveObject {
            var rest = words
            let literal = try Literal.read(&rest)
            guard case .table = literal, let next = rest.first, [",", ";", "}"].contains(next) else {
                throw Hades2SaveAdvanced.invalid
            }
            return try tree(literal, root: root)
        }

        private func tree(_ value: Literal, root: LuaValue) throws -> SaveObject {
            guard case let .table(fields, members) = value else {
                return ["kind": "unknown", "text": value.text, "evidence": "unknown", "children": []]
            }
            var children = [SaveObject]()
            let paths = ["PathTrue", "PathFalse", "Path"]
            let selectors = fields.filter { paths.contains($0.0) }
            if let (name, args) = selectors.first {
                guard selectors.count == 1, case let .table(keys, parts) = args,
                      keys.isEmpty, !parts.isEmpty else { throw Hades2SaveAdvanced.invalid }
                let path = try parts.map { part -> String in
                    guard case let .string(component) = part,
                          component.wholeMatch(of: #/[A-Za-z_][A-Za-z0-9_]*/#) != nil else {
                        throw Hades2SaveAdvanced.invalid
                    }
                    return component
                }
                if fields.contains(where: { $0.0 == "Comparison" }) {
                    guard name == "Path", fields.contains(where: { $0.0 == "Value" }) else {
                        throw Hades2SaveAdvanced.invalid
                    }
                }
                let (evidence, observation) = try observe(path, root: root)
                let predicates = fields.filter { $0.0 != name }.map { $0.0 + ": " + $0.1.text }
                let suffix = predicates.isEmpty ? "" : " / " + predicates.joined(separator: ", ")
                children.append(["kind": "path", "text": name + ": " + path.joined(separator: ".") + suffix,
                                 "evidence": evidence, "observation": observation, "children": []])
            }
            for (key, item) in fields where !paths.contains(key) {
                if !selectors.isEmpty && ["HasAll", "HasAny", "HasNone", "Comparison", "Value", "Min", "Max"].contains(key) {
                    continue
                }
                if ["NamedRequirements", "NamedRequirementsFalse", "FunctionName", "ChanceToPlay"].contains(key) {
                    children.append(["kind": "dynamic", "text": key + ": " + item.text,
                                     "evidence": "unknown", "children": []])
                } else if case let .table(subfields, values) = item {
                    var nodes = try values.map { try tree($0, root: root) }
                    if key == "OrRequirements" || key == "GameStateRequirements" {
                        guard subfields.isEmpty else { throw Hades2SaveAdvanced.invalid }
                    } else {
                        nodes += try subfields.map { try tree(.table([$0], []), root: root) }
                    }
                    children.append(["kind": key == "OrRequirements" ? "or" : "and", "text": key,
                                     "evidence": "unknown", "children": nodes])
                } else {
                    children.append(["kind": "predicate", "text": key + ": " + item.text,
                                     "evidence": "unknown", "children": []])
                }
            }
            children += try members.map { try tree($0, root: root) }
            return group("AND", children)
        }

        // Match the native scene/line split at the first Cue assignment.
        // Conditions outside the literal subset must not disappear.
        func sceneRequirements(root: LuaValue) throws -> [SaveObject] {
            let text = body as NSString
            let tokens = Hades2SaveSources.tokens.matches(in: body, range: NSRange(location: 0, length: text.length))
                .filter { !text.substring(with: $0.range).hasPrefix("--") }
            let words = tokens.map { text.substring(with: $0.range) }
            var scope = "scene", requirements = [SaveObject]()
            for i in words.indices where i + 1 < words.count && words[i + 1] == "=" {
                let bracketed = words[i] == "]" && i >= 2 && words[i - 2] == "["
                    && ["'", "\""].contains(words[i - 1].prefix(1))
                let key = bracketed ? String(words[i - 1].dropFirst().dropLast()) : words[i]
                if key == "Cue" { scope = "line" }
                guard ["GameStateRequirements", "LineRequirements", "Requirements"].contains(key) else { continue }
                guard !bracketed else { throw Hades2SaveAdvanced.invalid }
                let sourceLine = line + body.utf16.prefix(tokens[i].range.location).count { $0 == 10 }
                requirements.append(["line": sourceLine, "scope": scope,
                                     "tree": try conditionTree(words.dropFirst(i + 2), root: root)])
            }
            return requirements
        }

        func read(_ id: String, inherited: Bool, root: LuaValue, zh: Bool) throws
            -> (parents: [String], requirements: [SaveObject]) {
            let words = Hades2SaveSources.words(body)
            var depth = 0, parents = [String](), conditions = [String: SaveObject]()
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
                    guard !bracketed, conditions[key] == nil else { throw Hades2SaveAdvanced.invalid }
                    conditions[key] = try conditionTree(words.dropFirst(i + 2), root: root)
                case "InheritFrom":
                    guard !bracketed, i + 2 < words.count, words[i + 2] == "{" else {
                        throw Hades2SaveAdvanced.invalid
                    }
                    parents = try words.dropFirst(i + 3).prefix { $0 != "}" }.compactMap { item in
                        if item == "," || item == ";" { return nil }
                        guard item.wholeMatch(of: #/"[A-Za-z_][A-Za-z0-9_]*"/#) != nil else {
                            throw Hades2SaveAdvanced.invalid
                        }
                        return String(item.dropFirst().dropLast())
                    }
                default: break
                }
            }
            var requirements = [SaveObject]()
            for (key, title) in [("UnlockGameStateRequirements", BackendFiles.localizedText("hades2.worker.saveQuestDetail.unlock.conditions", zh ? "zh-CN" : "en")),
                                 ("CompleteGameStateRequirements", BackendFiles.localizedText("hades2.worker.saveQuestDetail.completion.conditions", zh ? "zh-CN" : "en")),
                                 ("SetupEvents", BackendFiles.localizedText("hades2.worker.saveQuestDetail.stage.conditions.selected.by.native.runtime", zh ? "zh-CN" : "en"))] {
                guard let condition = conditions[key] else { continue }
                let suffix = inherited ? (BackendFiles.localizedText("hades2.worker.saveQuestDetail.inherited.definition", zh ? "zh-CN" : "en")) : ""
                requirements.append(["line": line, "scope": id + " · " + key, "tree": group(title + suffix, [condition])])
            }
            return (parents, requirements)
        }
    }

    private var roots = [String]()
    private var inputs = [String]()
    private var sourceIdentity = ""
    private var errors = [SaveObject]()
    var complete: Bool { errors.isEmpty }
    private var reset: String?
    private var resetTargets = Set<Data>()
    private var quests = [String: [Definition]]()
    private let expected: String
    enum Scope {
        case quests
        case scenes(String?)
    }
    private let scope: Scope
    private var scenes = Hades2SaveScenes()
    private var sceneScripts = [(String, String)]()

    // Use the same compact ASCII JSON tokens as Python's source manifest.
    private func quote(_ text: String) -> String { Hades2SaveAdvanced.Key.text(text).identity }

    init(_ files: InvestigationInputs, expected: String, scope: Scope = .quests, read: (URL) -> Data?) {
        self.expected = expected
        self.scope = scope
        roots = files.roots
        for member in files.members { capture(member, read: read) }
        let manifest = #"{"roots":[\#(roots.map(quote).joined(separator: ","))],"inputs":[\#(inputs.joined(separator: ","))]}"#
        sourceIdentity = saveHash(Data(manifest.utf8))
        inputs.removeAll()
        if reset != expected {
            quests.removeAll()
            scenes = Hades2SaveScenes()
        } else if case let .scenes(target) = scope {
            // Preserve script-first manifest order, but resolve Event IDs
            // against the localized text from this same capture.
            for (name, script) in sceneScripts { scenes.scan(script, file: name, target: target) }
        }
        sceneScripts.removeAll()
    }

    private mutating func capture(_ member: InvestigationInputs.Member, read: (URL) -> Data?) {
        let (owner, name) = (member.owner, member.name)
        let data = read(member.url)
        let digest = data.map(saveHash)
        inputs.append("[\(quote(owner)),\(quote(name)),\(digest.map(quote) ?? "null")]")
        if owner == "Scripts", name == "StoryResetData.lua" { reset = digest }
        guard let data, let raw = String(data: data, encoding: .utf8) else {
            errors.append(["input": owner + "/" + name, "reason": data == nil ? "unreadable" : "invalidEncoding"])
            return
        }
        let script = raw.hasPrefix("\u{feff}") ? String(raw.dropFirst()) : raw
        if case let .scenes(target) = scope {
            if owner == "Scripts", name == "StoryResetData.lua", digest == expected {
                resetTargets = Hades2SaveSources.resetNames(script)
            }
            if owner != "Scripts" { scenes.read(script, language: owner) }
            else if target.map({ script.contains($0) }) ?? true { sceneScripts.append((name, script)) }
            return
        }
        guard owner == "Scripts", raw.contains("QuestData") else { return }
        let breaks = script.utf16.enumerated().compactMap { $0.element == 10 ? $0.offset : nil }
        Hades2SaveSources.scan(script) { table, id, body, offset in
            guard table == "QuestData" else { return }
            let line = 1 + breaks.prefix { $0 < offset }.count
            quests[id, default: []].append(Definition(file: name, line: line, body: body))
        }
    }

    func questDetail(_ name: String, file: Hades2SaveDocument, title: String, language: String) throws -> SaveObject {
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
            let authored = try source.read(id, inherited: id != name, root: file.values[0], zh: language == "zh-CN")
            definitions.append(["file": source.file, "line": source.line, "partner": false,
                                "requirements": authored.requirements, "cueIDs": []])
            active.insert(id)
            for parent in authored.parents { try collect(parent) }
            active.remove(id)
        }
        try collect(name)
        return context.merging([
            "scene": "quest:" + name, "status": status,
            "reason": BackendFiles.localizedText("hades2.worker.saveQuest.shows.authored.conditions.and.investigation.results.edit.saved.f", language),
            "blockReasonCode": unresolved.isEmpty ? "questContextReadOnly" : "questSourceUnresolved",
            "character": title, "definitions": definitions,
            "sourceResolution": unresolved.isEmpty ? "resolved" : "unresolved", "unresolvedOwners": unresolved,
            "lines": [], "language": language,
        ]) { _, value in value }
    }

    private var context: SaveObject {
        sourceContext.merging(["canStage": false, "stageID": "", "futureEligibility": "unknown"]) { _, value in value }
    }

    private var sourceContext: SaveObject {
        let verification = reset == expected ? "matched" : (reset == nil ? "missing" : "mismatch")
        let provenance: SaveObject = [
            "roots": roots, "storyResetSHA256": reset as Any? ?? NSNull(), "expectedStoryResetSHA256": expected,
            "storyResetVerification": verification, "buildVerification": "unverified",
            "limitation": "The complete installed script/localization set has no supported-build digest manifest.",
        ]
        return [
            "sourceStatus": verification == "matched" ? "available" : verification,
            "sourceIdentity": sourceIdentity, "sourceProvenance": provenance, "sourceErrors": errors,
        ]
    }

    func page(file: Hades2SaveDocument, language: String, search: String, filter: String,
              offset: Int, limit: Int, includeUnobserved: Bool) -> SaveObject {
        var evidence = sourceContext
        let result = scenes.investigation(file: file, language: language, source: evidence, resetTargets: resetTargets, search: search,
                                          filter: filter, offset: offset, limit: limit, includeUnobserved: includeUnobserved)
        evidence["items"] = result.items
        evidence["total"] = result.total
        return evidence
    }

    func sceneDetail(_ name: String, file: Hades2SaveDocument, language: String) throws -> SaveObject {
        let evidence = context
        guard let row = scenes.investigation(file: file, language: language, source: evidence, resetTargets: resetTargets, selected: name).items.first
        else { throw Hades2SaveAdvanced.invalid }
        let sources = scenes.definitions
        let definitions: [SaveObject] = try sources.map { item in
            let source = Definition(file: item.file, line: item.line, body: item.body)
            return ["file": item.file, "line": item.line, "partner": item.partner, "cueIDs": item.cues,
                    "requirements": try source.sceneRequirements(root: file.values[0])]
        }
        return evidence.merging([
            "scene": name, "status": row["status"]!, "reason": row["reason"]!, "blockReasonCode": row["blockReasonCode"]!,
            "canStage": row["canStage"]!, "stageID": row["stageID"]!,
            "character": row["group"]!,
            "definitions": definitions, "sourceResolution": definitions.isEmpty ? "unresolved" : "resolved",
            "lines": scenes.textRecords(name), "language": language,
        ]) { _, value in value }
    }
}

/// Parsed source only. Save observations are projected from the current workspace on every query.
struct Hades2InvestigationPageCache {
    private var previous: (inputs: InvestigationInputs, expected: String, evidence: InvestigationEvidence)?

    fileprivate mutating func evidence(_ installation: Hades2Installation, expected: String,
                                       read: (URL) -> Data?) -> InvestigationEvidence {
        let inputs = InvestigationInputs(installation)
        if let previous, previous.expected == expected && previous.inputs == inputs { return previous.evidence }
        let fresh = InvestigationEvidence(inputs, expected: expected, scope: .scenes(nil), read: read)
        // Do not retain a partial read or evidence captured while the input set changed.
        previous = fresh.complete && inputs == InvestigationInputs(installation)
            ? (inputs, expected, fresh) : nil
        return fresh
    }
}

extension Hades2SaveCodec {
    func investigationPage(_ file: Hades2SaveDocument, language: String, search: String, filter: String,
                           offset: Int, limit: Int, includeUnobserved: Bool = false) throws -> SaveObject {
        guard let expected = storyHash else {
            throw WorkerFailure("invalid_request", "hades2.saveEditor.error.evidenceUnavailable")
        }
        return investigationPages.evidence(installation, expected: expected, read: readInstalledSource)
            .page(file: file, language: language, search: search, filter: filter,
                  offset: offset, limit: limit, includeUnobserved: includeUnobserved)
    }

    func investigationDetail(_ id: String, file: Hades2SaveDocument, language: String) throws -> SaveObject {
        guard id.unicodeScalars.count <= 512, ["en", "zh-CN"].contains(language) else { throw Hades2SaveAdvanced.invalid }
        guard let expected = storyHash else {
            throw WorkerFailure("invalid_request", "hades2.saveEditor.error.evidenceUnavailable")
        }
        let scene = String(id.dropFirst("investigate:".count))
        if !scene.hasPrefix("quest:") {
            return try InvestigationEvidence(InvestigationInputs(installation), expected: expected,
                                             scope: .scenes(scene), read: readInstalledSource)
                .sceneDetail(scene, file: file, language: language)
        }
        let name = String(scene.dropFirst("quest:".count))
        guard Self.questIDs.contains(where: { $0.utf8.elementsEqual(name.utf8) }) else { throw Hades2SaveAdvanced.invalid }
        let title = text?.locationName(name, language) ?? (BackendFiles.localizedText("hades2.worker.saveQuest.quest", language)) + name
        return try InvestigationEvidence(InvestigationInputs(installation), expected: expected, read: readInstalledSource)
            .questDetail(name, file: file, title: title, language: language)
    }
}
