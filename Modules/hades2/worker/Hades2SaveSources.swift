import Foundation

/// Snapshot scoped to one Hades II Save request, never attached to a save candidate.
struct Hades2SaveSources {
    struct Reward: Equatable {
        let resource: String
        let amount: Int
        let ignoreLast: Bool
        let callbackPaths: [[String]]
        let evidence: [String: [String: String]]
    }

    var knownQuests: Set<String> { Set(quests.entries.keys).intersection(Hades2SaveCodec.questIDs) }

    func questSearchTerms(_ id: String) -> [String] { quests.entries[id] ?? [] }

    private(set) var resetTargets = Set<Data>()
    let verifiedStoryHash: String
    let sceneText: URL
    private(set) var sceneScripts = [(name: String, data: Data)]()

    private var quests = Definitions()
    private var resources = Definitions()
    private var rewardOwners: Result<[String: String], SaveFailure> = .failure(
        Hades2SaveSources.invalid("Save Editor quest reward mutation owners have no verified supported-build source hashes."))

    private struct Manifest: Decodable {
        struct Owner: Decodable { let files: [String: String] }
        let owners: [String: Owner]
    }

    // Native workers consume the staged module layout. The module's declared
    // destination is authoritative, not a similarly named file in game data.
    static func reference(in manifest: SaveObject) -> URL? {
        let name: String
        if manifest["packSchemaVersion"] != nil {
            let matches = (manifest["resources"] as? [String] ?? []).filter {
                $0 == "hades2.installed_source_hashes.json"
            }
            guard matches.count == 1 else { return nil }
            name = matches[0]
        } else {
            let matches = (manifest["appResources"] as? [SaveObject] ?? []).filter {
                $0["source"] as? String == "@supportedBuild/installed_source_hashes.json"
            }
            guard matches.count == 1, let destination = matches[0]["destination"] as? String else { return nil }
            name = destination
        }
        let module = WorkerConfiguration.manifestURL.deletingLastPathComponent().resolvingSymlinksInPath()
        let file = module.appendingPathComponent(name)
        return file.resolvingSymlinksInPath().path.hasPrefix(module.path + "/") ? file : nil
    }

    init(installation: Hades2Installation, reference: URL?, read: (URL) -> Data?) throws {
        guard case let .selected(bundle, _) = installation else {
            throw SaveFailure("invalid_request", "hades2.saveEditor.error.evidenceUnavailable",
                              "No selected Hades II installation for quest rewards.")
        }
        guard let reference else {
            throw SaveFailure("invalid_request", "hades2.saveEditor.error.evidenceUnavailable",
                              "Missing supported Hades II source declaration.")
        }
        try self.init(game: bundle, reference: reference, read: read)
    }

    // Arcana reports the packaged declaration's status without scanning
    // installed quest scripts or requiring an installation to edit a card.
    private static func declaration(_ reference: URL?) -> Manifest? {
        guard let reference, let manifest = try? JSONDecoder().decode(Manifest.self, from: Data(contentsOf: reference)),
              let reset = manifest.owners["storyReset"]?.files, Set(reset.keys) == ["StoryResetData.lua"],
              manifest.owners.values.allSatisfy({ !$0.files.isEmpty && $0.files.allSatisfy { name, hash in
                  !name.isEmpty && !name.contains("/") && hash.wholeMatch(of: #/[a-f0-9]{64}/#) != nil
              } }) else { return nil }
        return manifest
    }

    static func storyHash(_ reference: URL?) -> String? {
        declaration(reference)?.owners["storyReset"]?.files["StoryResetData.lua"]
    }

    static func roots(_ game: URL) -> (scripts: URL, text: URL)? {
        let pairs = [("Contents/Resources/Content", "Game/Text"), ("Contents/Resources", "Game/Text"),
                     ("Content", "Game/Text"), ("sources", "Text")]
        let fs = FileManager.default
        func directory(_ url: URL) -> Bool {
            var isDirectory = ObjCBool(false)
            return fs.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
        }
        guard let base = pairs.first(where: { prefix, text in
            directory(game.appendingPathComponent(prefix + "/Scripts"))
                && directory(game.appendingPathComponent(prefix + "/" + text))
        }) else { return nil }
        return (game.appendingPathComponent(base.0 + "/Scripts"), game.appendingPathComponent(base.0 + "/" + base.1))
    }

    init(game: URL, reference: URL, read: (URL) -> Data? = { FileManager.default.contents(atPath: $0.path) }) throws {
        guard let manifest = Self.declaration(reference), let reset = manifest.owners["storyReset"]?.files else {
            throw SaveFailure("invalid_request", "hades2.saveEditor.error.evidenceUnavailable",
                              "Missing or invalid Hades II supported source declaration.")
        }
        verifiedStoryHash = reset["StoryResetData.lua"]!
        let declared = manifest.owners["questRewardOwners"]?.files
        guard let (root, text) = Self.roots(game) else { throw Self.invalid("Missing selected Hades II source roots.") }
        sceneText = text
        let fs = FileManager.default
        var digests = [String: String]()
        guard let filenames = try? fs.contentsOfDirectory(atPath: root.path) else {
            throw Self.invalid("Unreadable selected Hades II source root.")
        }
        for name in filenames.sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) })
            where name.hasSuffix(".lua") && !name.hasPrefix("._") {
            guard let data = read(root.appendingPathComponent(name)) else { continue }
            if reset[name] != nil || declared?[name] != nil { digests[name] = saveHash(data) }
            guard let raw = String(data: data, encoding: .utf8) else { continue }
            let script = raw.hasPrefix("\u{feff}") ? String(raw.dropFirst()) : raw
            // Authored line sets are not confined to NPCData files. The
            // scene reader, not the filename, identifies eligible assignments.
            sceneScripts.append((name, data))
            if name == "StoryResetData.lua" { resetTargets = Self.resetNames(script) }
            if script.contains("QuestData") || script.contains("ResourceData") {
                Self.scan(script) { owner, id, body, _ in
                    if owner == "QuestData" { quests.entries[id, default: []].append(body) }
                    else { resources.entries[id, default: []].append(body) }
                }
            }
        }
        guard reset.allSatisfy({ digests[$0.key] == $0.value }) else {
            throw Self.invalid("Unverified StoryResetData.lua.")
        }
        // StoryReset admits authored quest search. Only a complete match of
        // the separate mutation owners can authorize a grant from this capture.
        guard let declared else { return }
        if !Set(["ResourceData.lua", "ResourceLogic.lua", "QuestLogLogic.lua"]).isSubset(of: declared.keys) {
            rewardOwners = .failure(Self.invalid("Save Editor quest reward mutation owners have incomplete supported-build source hashes."))
        } else if !declared.allSatisfy({ digests[$0.key] == $0.value }) {
            rewardOwners = .failure(Self.invalid("Save Editor quest reward mutation owners do not match their verified source capture."))
        } else {
            rewardOwners = .success(declared)
        }
    }

    func reward(for id: String) throws -> Reward {
        let owners = try rewardOwners.get()
        guard Hades2SaveCodec.questIDs.contains(id) else { throw Self.invalid("Unknown quest: " + id) }
        let rule = try quests.fields(id)
        guard let resource = rule["RewardResourceName"].map(Self.scalar),
              Hades2SaveCodec.resourceIDs.contains(resource),
              let token = rule["RewardResourceAmount"], token.wholeMatch(of: #/[0-9]+/#) != nil,
              let amount = Int(token), (1...Hades2SaveCodec.maxInteger).contains(amount) else {
            throw Self.invalid("Save Editor quest reward is not an exact supported resource/integer literal.")
        }
        let policy = try resources.fields(resource)
        let callback = policy["OnAddedFunctionName"].map(Self.scalar)
        let ignore = policy["IgnoreAsLastResourceGained"].map(Self.scalar)
        guard callback == nil || callback == "OnGiftPointsAdded",
              ignore == nil || ignore == "true" || ignore == "false" else {
            throw Self.invalid("Unsupported reward callback or native resource policy.")
        }
        return Reward(resource: resource, amount: amount, ignoreLast: ignore == "true",
                      callbackPaths: callback == nil ? [] : [["CurrentRun", "Hero", "Traits"]],
                      evidence: ["reward": rule, "resource": policy, "owners": owners])
    }

    static func invalid(_ message: String) -> SaveFailure {
        SaveFailure("invalid_request", "hades2.saveEditor.error.typedLuaMutation", message)
    }

    // Mask comments and strings at the same UTF-16 offsets as the ownership scan.
    static let ignored = ##"--\[(=*)\[[\s\S]*?(?:\]\1\]|\z)|--[^\n]*|\[(=*)\[[\s\S]*?(?:\]\2\]|\z)|"(?:\\[\s\S]|[^"\\])*(?:"|\z)|'(?:\\[\s\S]|[^'\\])*(?:'|\z)"##
    private static let mask = try! NSRegularExpression(pattern: ignored)
    private static let assignment = try! NSRegularExpression(pattern:
        #"(?m)(?:^[ \t]*([A-Za-z_][A-Za-z0-9_]*)[ \t]*=[ \t]*(?:\r?\n[ \t]*)?|\bOverwriteTableKeys\s*\(\s*(QuestData|ResourceData)\s*,\s*)\{"#)
    private static let inlineMember = try! NSRegularExpression(pattern:
        #"(?<=[{,;])[ \t]*([A-Za-z_][A-Za-z0-9_]*)[ \t]*=[ \t]*(?:\r?\n[ \t]*)?\{"#)
    static let tokens = try! NSRegularExpression(pattern: ignored + #"|[A-Za-z_][A-Za-z0-9_]*|-?\d+(?:\.\d+)?|[^\s]"#)

    // Both the read-only evidence and the verified reward path recognize
    // the same immediate members. Keep the assignment offset for source lines.
    static func scan(_ source: String, visit: (String, String, String, Int) -> Void) {
        let text = source as NSString
        let bounds = NSRange(location: 0, length: text.length)
        var masked = Array(source.utf16)
        for match in Self.mask.matches(in: source, range: bounds) {
            for p in Range(match.range)! where masked[p] != 10 && masked[p] != 13 { masked[p] = 32 }
        }
        typealias Member = (name: String, offset: Int)
        var named = [Int: Member]()
        let scan = String(decoding: masked, as: UTF16.self)
        for match in Self.assignment.matches(in: scan, range: bounds) {
            let group = match.range(at: 1).location == NSNotFound ? 2 : 1
            named[NSMaxRange(match.range) - 1] = (text.substring(with: match.range(at: group)), match.range.location)
        }
        var members = [Int: Member]()
        for match in Self.inlineMember.matches(in: scan, range: bounds) {
            members[NSMaxRange(match.range) - 1] = (text.substring(with: match.range(at: 1)), match.range.location)
        }
        var opens = [Int]()
        for (i, c) in masked.enumerated() {
            if c == 123 { opens.append(i) }
            if c == 125, let start = opens.popLast(), let parent = opens.last, let member = named[start] ?? members[start] {
                let body = NSRange(location: start, length: i - start + 1)
                if let owner = named[parent]?.name, owner == "QuestData" || owner == "ResourceData" {
                    visit(owner, member.name, text.substring(with: body), member.offset)
                }
            }
        }
    }

    static func words(_ body: String) -> [String] {
        let raw = body as NSString
        return tokens.matches(in: body, range: NSRange(location: 0, length: raw.length))
            .map { raw.substring(with: $0.range) }.filter { !$0.hasPrefix("--") }
    }

    /// Only direct string items in the captured StoryResetData.TextLines table
    /// are targets. Comments, other owners, nested tables and dynamic values are not.
    static func resetNames(_ source: String) -> Set<Data> {
        let tokens = words(source)
        var depth = 0, blocks = 0, roots = 0, lists = 0
        var rootLevel: Int?, listLevel: Int?
        var ids = Set<Data>()
        for i in tokens.indices {
            let word = tokens[i]
            if ["if", "function", "do", "repeat"].contains(word) { blocks += 1 }
            else if word == "end" || word == "until" { blocks -= 1 }
            if depth == 0, blocks == 0, word == "StoryResetData", i + 1 < tokens.count,
               i == 0 || ![".", ":", "local"].contains(tokens[i - 1]) {
                if tokens[i + 1] == "=" {
                    roots += 1
                    guard i + 2 < tokens.count, tokens[i + 2] == "{" else { return [] }
                } else if i + 3 < tokens.count, tokens[(i + 1)...(i + 3)].elementsEqual([".", "TextLines", "="]) {
                    return [] // A later replacement is not the captured literal list.
                }
            }
            if word == "{" {
                if depth == 0, blocks == 0, i >= 2, tokens[i - 2] == "StoryResetData", tokens[i - 1] == "=",
                   i == 2 || ![".", ":", "local"].contains(tokens[i - 3]) {
                    rootLevel = depth + 1
                } else if rootLevel == depth, i >= 3, ["{", ",", ";"].contains(tokens[i - 3]),
                          tokens[i - 2] == "TextLines", tokens[i - 1] == "=" {
                    lists += 1
                    listLevel = depth + 1
                }
                depth += 1
            } else if word == "}" {
                if depth == listLevel { listLevel = nil }
                if depth == rootLevel { rootLevel = nil }
                depth -= 1
            } else if word == "(" || word == "[" { depth += 1 }
            else if word == ")" || word == "]" { depth -= 1 }
            else if depth == listLevel, i > 0, i + 1 < tokens.count,
                    ["{", ",", ";"].contains(tokens[i - 1]), [",", ";", "}"].contains(tokens[i + 1]),
                    word.wholeMatch(of: #/"[A-Za-z0-9_]+"|'[A-Za-z0-9_]+'/#) != nil {
                ids.insert(Data(word.dropFirst().dropLast().utf8))
            }
        }
        return roots == 1 && lists == 1 && depth == 0 && blocks == 0 ? ids : []
    }

    private static func scalar(_ token: String) -> String {
        guard token.hasPrefix("\""), token.hasSuffix("\"") else { return token }
        return String(token.dropFirst().dropLast())
    }

    private struct Definitions {
        var entries = [String: [String]]()

        func fields(_ id: String, visiting: Set<String> = []) throws -> [String: String] {
            guard let items = entries[id], items.count == 1, !visiting.contains(id) else {
                throw invalid("Save Editor reward source is missing, duplicated or cyclic: " + id)
            }
            let words = Hades2SaveSources.words(items[0])
            var local = [String: String]()
            var parents = [String]()
            var depth = 1
            var seen = Set<String>()
            let keys = ["InheritFrom", "RewardResourceName", "RewardResourceAmount", "OnAddedFunctionName",
                        "IgnoreAsLastResourceGained"]
            var pending: (key: String, start: Int)?
            for i in words.indices.dropFirst() {
                let token = words[i]
                if depth == 1, let (key, start) = pending, [",", ";", "}"].contains(token) {
                    guard start < i else { throw invalid("Missing value for " + key) }
                    let value = words[start..<i]
                    if key == "InheritFrom" {
                        guard value.first == "{", value.last == "}" else {
                            throw invalid("Save Editor reward inheritance is dynamic.")
                        }
                        parents = value.dropFirst().dropLast().filter { ![",", ";"].contains($0) }.map(scalar)
                    } else {
                        local[key] = value.joined(separator: " ")
                    }
                    pending = nil
                }
                if token == "{" { depth += 1 }
                if token == "}" { depth -= 1 }
                guard depth == 1 else { continue }
                var key = token, end = i + 1
                if token == "[", ["{", ",", ";"].contains(words[i - 1]),
                   i + 2 < words.count, words[i + 2] == "]", ["'", "\""].contains(words[i + 1].prefix(1)) {
                    key = String(words[i + 1].dropFirst().dropLast())
                    end += 2
                }
                guard keys.contains(key), end < words.count, words[end] == "=" else { continue }
                guard seen.insert(key).inserted else {
                    throw invalid("Save Editor native source has a duplicate field: " + key)
                }
                pending = (key, end + 1)
            }
            var resolved = [String: String]()
            for parent in parents {
                for (key, value) in try fields(parent, visiting: visiting.union([id])) {
                    if let earlier = resolved[key], earlier != value, local[key] == nil {
                        throw invalid("Save Editor inherited reward field has ambiguous values: " + key)
                    }
                    resolved[key] = value
                }
            }
            return resolved.merging(local, uniquingKeysWith: { _, own in own })
        }
    }
}
