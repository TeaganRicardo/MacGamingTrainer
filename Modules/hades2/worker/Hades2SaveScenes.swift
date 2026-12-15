import Foundation

/// Observational context for existing playback and choice fields. Source text
/// never supplies a saved value, a new path or permission to mutate a scene.
struct Hades2SaveScenes {
    private struct Scene {
        let person: String
        var cues = [String]()
    }

    // Consume literals and comments before braces, so a quoted example or
    // commented assignment cannot make a voice list an authored scene.
    private static let lua = try! NSRegularExpression(pattern: Hades2SaveSources.ignored +
        #"|(?m:^[ \t]*(?<table>[A-Za-z_][A-Za-z0-9_]*)[ \t]*=[ \t]*(?:\r?\n[ \t]*)?\{)|\bCue\s*=\s*"/VO/(?<cue>(?:\\.|[^"\\])*)"|[{}]"#)
    private static let sjsonIgnored = #"//[^\n]*|/\*[\s\S]*?(?:\*/|\z)|"(?:\\[\s\S]|[^"\\])*(?:"|\z)|'(?:\\[\s\S]|[^'\\])*(?:'|\z)"#
    private static let sjson = try! NSRegularExpression(pattern: sjsonIgnored +
        #"|\b(Id|Event|Speaker|DisplayName)\s*=\s*"((?:\\.|[^"\\])*)"|(\bId(?:\s|"# + sjsonIgnored + #")*=)|[{}]"#)

    private var scenes = [Data: Scene]()
    private var lines = [String: [Data: [String]]]()
    private var events = [Data: [String]]()
    private var extras = [Data: [String]]()
    private var speakers = [Data: String]()
    // Only an explicit Detail retains the requested definition bodies.
    struct Definition {
        let file: String, line: Int, body: String, cues: [String], partner: Bool
    }
    private(set) var definitions = [Definition]()

    // Cache only parsed source evidence on this installation's codec. Every
    // lookup checks all selected file bytes, including newly added/removed files.
    private var hashes = [String: String]()

    private mutating func refresh(_ source: Hades2SaveSources) {
        var inputs = [String: String]()
        for (name, data) in source.sceneScripts { inputs[name] = saveHash(data) }
        var texts = [(String, Data)]()
        for language in ["en", "zh-CN"] {
            let root = source.sceneText.appendingPathComponent(language)
            guard let files = FileManager.default.enumerator(atPath: root.path) else { continue }
            let paths = files.compactMap { $0 as? String }.filter {
                $0.hasSuffix(".sjson") && !($0 as NSString).lastPathComponent.hasPrefix("._")
            }.sorted { $0.split(separator: "/").lexicographicallyPrecedes($1.split(separator: "/")) }
            for path in paths {
                let url = root.appendingPathComponent(path)
                guard let data = FileManager.default.contents(atPath: url.path) else { continue }
                inputs[url.path] = saveHash(data)
                texts.append((language, data))
            }
        }
        guard inputs != hashes else { return }
        self = Hades2SaveScenes()
        hashes = inputs
        // A Story lookup can match a scene through its localized Event
        // even when the script has no local cue. Index aliases first.
        for (language, data) in texts {
            if let text = String(data: data, encoding: .utf8) { read(text, language: language) }
        }
        for (name, data) in source.sceneScripts {
            let script = String(decoding: data.dropFirst(data.starts(with: [0xef, 0xbb, 0xbf]) ? 3 : 0), as: UTF8.self)
            scan(script, file: name)
        }
    }

    mutating func scan(_ script: String, file: String, target: String? = nil) {
        let person = file.hasPrefix("NPCData_") ? String(file.dropFirst("NPCData_".count).prefix { $0 != "." }) : ""
        let text = script as NSString
        var stack = [(name: String, source: NSRange?, firstCue: Int)](), cues = [String]()
        var hits = [(offset: Int, key: Data, cues: Range<Int>, definition: Definition?)]()
        for token in Self.lua.matches(in: script, range: NSRange(location: 0, length: text.length)) {
            if token.range(withName: "table").location != NSNotFound {
                let name = text.substring(with: token.range(withName: "table"))
                // Outside TextLineSets, only an explicit Event can link this
                // assignment. A voice-list owner is not itself a scene.
                let direct = stack.last?.name.hasSuffix("TextLineSets") == true
                let linked = !name.hasSuffix("VoiceLines") && !name.hasSuffix("TextLineSets")
                    && (extras[Data(name.utf8)] != nil || Hades2SaveNarrative.storyIDs.contains(Data(name.utf8)))
                let selected = (direct || linked) && target?.utf8.elementsEqual(name.utf8) != false
                stack.append((name, selected ? token.range : nil, cues.count))
            } else if token.range(withName: "cue").location != NSNotFound {
                cues.append(text.substring(with: token.range(withName: "cue")))
            } else if text.character(at: token.range.location) == 123 {
                stack.append(("", nil, cues.count))
            } else if text.character(at: token.range.location) == 125, let frame = stack.popLast(),
                      let assignment = frame.source {
                let key = Data(frame.name.utf8), spoken = cues[frame.firstCue...]
                var definition: Definition?
                if target != nil || spoken.isEmpty {
                    let start = NSMaxRange(assignment) - 1
                    let body = text.substring(with: NSRange(location: start, length: NSMaxRange(token.range) - start))
                    let words = Hades2SaveSources.words(body)
                    let partner = words.contains { $0 == "Partner" || $0 == "CopyDataFromPartner" }
                    guard !spoken.isEmpty || partner || ((extras[key] != nil || Hades2SaveNarrative.storyIDs.contains(key)) && words.contains("GameStateRequirements"))
                    else { continue }
                    if target != nil {
                        let line = 1 + script.utf16.prefix(assignment.location).count { $0 == 10 }
                        definition = Definition(file: file, line: line, body: body,
                                                cues: Array(spoken), partner: partner)
                    }
                }
                hits.append((assignment.location, key, frame.firstCue..<cues.count, definition))
            }
        }
        // Nested assignments close inside-out. Their definitions and cues
        // follow opening order, even if both use the same Event identity.
        for hit in hits.sorted(by: { $0.offset < $1.offset }) {
            scenes[hit.key, default: Scene(person: person)].cues += cues[hit.cues]
            if let definition = hit.definition { definitions.append(definition) }
        }
    }

    // Authored text needs every direct translation, not the first inherited
    // display label. Event aliases follow the explicit Lua cue sequence.
    mutating func read(_ source: String, language: String) {
        let text = source as NSString
        var openings = [(start: Int, count: Int)]()
        var latestOpen = -1, idCount = 0, idOwner = -1, id = ""
        var display = (offset: -1, value: ""), alias = (offset: -1, value: ""), speaker = (offset: -1, value: "")
        for token in Self.sjson.matches(in: source, range: NSRange(location: 0, length: text.length)) {
            let offset = token.range.location
            if token.range(at: 1).location != NSNotFound {
                let value = Self.unescape(text.substring(with: token.range(at: 2)))
                switch text.substring(with: token.range(at: 1)) {
                case "Id":
                    idCount += 1
                    idOwner = latestOpen
                    id = value
                case "DisplayName": display = (offset, value)
                case "Speaker": speaker = (offset, value)
                default: alias = (offset, value)
                }
            } else if token.range(at: 3).location != NSNotFound {
                // Count masked Id assignments too, even without a usable string value.
                idCount += 1
                idOwner = -1
            } else if text.character(at: offset) == 123 {
                latestOpen = offset
                openings.append((offset, idCount))
            } else if text.character(at: offset) == 125, let (start, count) = openings.popLast() {
                // Python admits one Id in the entire record, before any nested
                // brace. Later metadata does not erase the parent's fields.
                guard idCount == count + 1, idOwner == start, !id.isEmpty,
                      display.offset > start, !display.value.isEmpty, offset - start <= 50_000 else { continue }
                let name = display.value, event = alias.offset > start ? alias.value : ""
                let key = Data(id.utf8)
                lines[language, default: [:]][key, default: []].append(name)
                if speaker.offset > start, !speaker.value.isEmpty, speakers[key] == nil { speakers[key] = speaker.value }
                if !event.isEmpty {
                    events[key, default: []].append(event)
                    extras[Data(event.utf8), default: []].append(id)
                }
            }
        }
    }

    // Preserve Lua playback order; localized Event references may add
    // alternate or shared cues but cannot replace a scripted definition.
    private func orderedCues(_ key: Data) -> [String] {
        var seen = Set<Data>()
        return ((scenes[key]?.cues ?? []) + (extras[key] ?? [])).filter { seen.insert(Data($0.utf8)).inserted }
    }

    func textRecords(_ name: String) -> [SaveObject] {
        orderedCues(Data(name.utf8)).map { cue in
            let id = Data(cue.utf8)
            let aliases = Set((events[id] ?? []).map { Data($0.utf8) }).sorted { $0.lexicographicallyPrecedes($1) }
            return ["cueId": cue, "en": lines["en"]?[id] ?? [], "zhCN": lines["zh-CN"]?[id] ?? [],
                    "speaker": speakers[id] ?? "", "events": aliases.map { String(decoding: $0, as: UTF8.self) }]
        }
    }

    // Detail and paginated searches must agree on status, speaker and why
    // this observation cannot authorize a reset. Keys retain save-byte identity.
    func investigation(file: Hades2SaveDocument, language: String, source: SaveObject, selected: String? = nil,
                       search: String = "", filter: String = "all", offset: Int = 0, limit: Int = 1,
                       includeUnobserved: Bool = false) -> (items: [SaveObject], total: Int) {
        let state = try? file.gameState()
        var recorded = [Data: Bool](), ambiguous = Set<Data>(), invalidOwner = true
        if let table = try? state?.child("TextLinesRecord"), case .table = table {
            invalidOwner = false
            for entry in table.entries {
                guard case .string(let key) = entry.key, entry.key.text != nil else { continue }
                if recorded[key] != nil { ambiguous.insert(key) }
                else if case .boolean(true) = entry.value { recorded[key] = true }
                else { recorded[key] = false }
            }
        }
        let words = search.folding(options: .caseInsensitive, locale: nil).split(whereSeparator: \.isWhitespace)
        let candidates: Set<Data>
        if let selected {
            let key = Data(selected.utf8)
            guard recorded[key] != nil || extras[key] != nil || scenes[key] != nil ||
                    Hades2SaveNarrative.storyIDs.contains(key) else { return ([], 0) }
            candidates = [key]
        } else if words.isEmpty && filter == "all" && !includeUnobserved {
            candidates = Set(recorded.compactMap { $0.value ? $0.key : nil })
        } else {
            candidates = Hades2SaveNarrative.storyIDs.union(recorded.keys).union(extras.keys).union(scenes.keys)
        }
        let other = language == "en" ? "Other dialogue" : "其他对话"
        var matches = [(key: Data, status: String, group: String, order: Data)]()
        for key in candidates {
            let status: String
            if invalidOwner || ambiguous.contains(key) { status = "ambiguous" }
            else if recorded[key] == true { status = "recorded" }
            else if scenes[key] != nil || Hades2SaveNarrative.storyIDs.contains(key) { status = "notRecorded" }
            else { status = "unknown" }
            guard filter == "all" || filter == status else { continue }
            let scene = String(decoding: key, as: UTF8.self)
            let person = personFor(scene, key)
            if !words.isEmpty {
                let npc = person.isEmpty ? "" : "NPC_" + person + "_01"
                let id = Data(npc.utf8)
                var terms = [scene, person, npc, lines["en"]?[id]?.first ?? person, lines["zh-CN"]?[id]?.first ?? person]
                for cue in orderedCues(key) {
                    let id = Data(cue.utf8)
                    terms.append(cue)
                    terms += lines["en"]?[id] ?? []
                    terms += lines["zh-CN"]?[id] ?? []
                    terms += events[id] ?? []
                }
                let corpus = terms.joined(separator: " ").folding(options: .caseInsensitive, locale: nil)
                guard words.allSatisfy({ corpus.utf8.contains($0.utf8) }) else { continue }
            }
            let group = person.isEmpty ? other : person
            matches.append((key, status, group, Data(group.folding(options: .caseInsensitive, locale: nil).utf8)))
        }
        matches.sort {
            if ($0.status == "recorded") != ($1.status == "recorded") { return $0.status == "recorded" }
            if $0.order != $1.order { return $0.order.lexicographicallyPrecedes($1.order) }
            return $0.key.lexicographicallyPrecedes($1.key)
        }
        let items = matches.dropFirst(offset).prefix(limit).map { match -> SaveObject in
            let key = match.key, status = match.status
            let scene = String(decoding: key, as: UTF8.self)
            let person = personFor(scene, key)
            let npc = Data(("NPC_" + person + "_01").utf8)
            let named = !person.isEmpty && (scenes[key]?.person.isEmpty == false ||
                lines["en"]?[npc] != nil || lines["zh-CN"]?[npc] != nil)
            let label = lines[language]?[npc]?.first ?? person
            let english = lines["en"]?[npc]?.first ?? person
            let content = orderedCues(key).flatMap { lines[language]?[Data($0.utf8)] ?? [] }
            let block = Self.block(status, available: source["sourceStatus"] as? String == "available", state: state)
            return [
                "id": "investigate:" + scene, "domain": "investigate", "rawId": scene,
                "path": ["GameState", "TextLinesRecord", scene],
                "name": person.isEmpty ? scene : label + " · " + scene,
                "englishName": person.isEmpty ? scene : english + " · " + scene,
                "value": status == "recorded", "valueType": "boolean", "editable": false, "mutationKinds": [],
                "group": match.group, "entityId": named ? "person:" + person as Any : NSNull(),
                "entityName": named ? label as Any : NSNull(), "status": status, "snippet": content.first ?? "",
                "sourceStatus": source["sourceStatus"]!, "content": content.map(Hades2TextRendering.clean),
                "playbackKnown": scenes[key] != nil || Hades2SaveNarrative.storyIDs.contains(key),
                "sourceIdentity": source["sourceIdentity"]!, "reason": block.1, "blockReasonCode": block.0,
                "canStage": false, "stageID": "",
            ]
        }
        return (items, matches.count)
    }

    private func personFor(_ name: String, _ key: Data) -> String {
        if let person = scenes[key]?.person, !person.isEmpty { return person }
        return ["About", "Post", "With"].reduce(name) { $0.components(separatedBy: $1)[0] }
    }

    private static func block(_ status: String, available: Bool, state: LuaValue?) -> (String, String) {
        switch status {
        case _ where !available:
            return ("sourceUnavailable", "Game source missing or reset-manifest mismatch; native context unavailable.")
        case "recorded":
            // The Swift reader cannot authorize a reset or infer that a complete
            // companion history is safe to edit from the playback flag alone.
            if case .table? = try? state?.child("GiftTextLinesOrderRecord"),
               case .table? = try? state?.child("TextLinesChoiceRecord") {
                return ("invalidOwner", "The native dialogue owner was not validated for a standalone reset.")
            } else {
                return ("companionMissing", "Save Editor dialogue companion history is unavailable.")
            }
        case "notRecorded":
            return ("notPlayed", "No cold-save record: absence is not proof an event never occurred.")
        case "ambiguous":
            return ("ambiguousOwner", "Duplicate or inaccessible native record owner; write blocked.")
        default:
            return ("unverified", "No verified script scene identity: localization Event tags alone can name voice-line entrypoints.")
        }
    }

    private static func unescape(_ value: String) -> String {
        guard value.contains("\\") else { return value }
        var result = "", escaped = false
        for c in value.unicodeScalars {
            if escaped {
                switch c {
                case "n": result.append("\n")
                case "r": result.append("\r")
                case "t": result.append("\t")
                case "\"", "\\": result.unicodeScalars.append(c)
                default: result.append("\\"); result.unicodeScalars.append(c)
                }
                escaped = false
            } else if c == "\\" { escaped = true }
            else { result.unicodeScalars.append(c) }
        }
        return result
    }

    mutating func present(_ rows: [SaveObject], state: LuaValue, source: Hades2SaveSources,
                          search: String, language: String) throws -> [SaveObject] {
        refresh(source)
        let zh = language == "zh-CN"
        let narrative = Hades2SaveNarrative(zh: zh)
        let words = search.folding(options: .caseInsensitive, locale: nil).split(whereSeparator: \.isWhitespace)
        var result = rows, saved = Set<Data>(), played = Set<Data>(), indices = [Data: [Int]]()
        for (index, row) in rows.enumerated() where row["domain"] as? String == "dialogue" {
            let key = Data((row["rawId"] as! String).utf8)
            indices[key, default: []].append(index)
            if (row["id"] as! String).hasPrefix("dialogue:") {
                saved.insert(key)
                if saveBool(row["value"]) == true { played.insert(key) }
            }
        }

        // Authored NPC scenes can be found before their first playback. An
        // Event annotation alone only contributes terms to a stored row.
        var matches = [Data: (scene: Scene, cues: [String], content: [String])]()
        func label(_ person: String, _ locale: String) -> String {
            lines[locale]?[Data(("NPC_" + person + "_01").utf8)]?.first ?? person
        }
        for key in Set(scenes.keys).union(saved.intersection(extras.keys)) {
            let scene = scenes[key]
            var terms = [String(decoding: key, as: UTF8.self)]
            if let person = scene?.person {
                terms += [person, "NPC_" + person + "_01", label(person, "en"), label(person, "zh-CN")]
            }
            let cues = orderedCues(key)
            var content = [String]()
            for cue in cues {
                let id = Data(cue.utf8)
                terms.append(cue)
                terms += lines["en"]?[id] ?? []
                terms += lines["zh-CN"]?[id] ?? []
                terms += events[id] ?? []
                content += lines[language]?[id] ?? []
            }
            let corpus = terms.joined(separator: " ").folding(options: .caseInsensitive, locale: nil)
            guard words.allSatisfy({ corpus.utf8.contains($0.utf8) }) else { continue }
            for index in indices[key] ?? [] { result[index]["_search"] = [search] }
            if let scene { matches[key] = (scene, cues, content) }
        }

        // Within each NPC, recorded scenes precede the other scene IDs. Keep
        // saved field order, then unique spoken cues, then absent playbacks.
        let ordered = matches.keys.sorted {
            if played.contains($0) != played.contains($1) { return played.contains($0) }
            return $0.lexicographicallyPrecedes($1)
        }
        var spoken = [Data: Set<Data>](), absent = [SaveObject]()
        for key in ordered {
            let (scene, cues, content) = matches[key]!
            let person = Data(scene.person.utf8)
            let entity = "person:" + scene.person, name = label(scene.person, language)
            for cue in cues {
                let id = Data(cue.utf8)
                guard spoken[person, default: []].insert(id).inserted,
                      var field = try narrative.speech("/VO/" + cue, state: state) else { continue }
                let title = lines[language]?[id]?.first ?? (zh ? "未翻译台词" : "Untranslated line")
                let english = lines["en"]?[id]?.first ?? "Untranslated line"
                field["entityId"] = entity
                field["entityName"] = name
                field["name"] = (zh ? "语音记录 · " : "Speech history · ") + String(title.unicodeScalars.prefix(100))
                field["englishName"] = "Speech history · " + String(english.unicodeScalars.prefix(100))
                field["_search"] = [field["rawId"] as! String, title, english]
                result.append(field)
            }
            guard !content.isEmpty else { continue }
            let id = String(decoding: key, as: UTF8.self)
            let text = content.map(Hades2TextRendering.clean)
            func present(_ row: inout SaveObject) {
                let playback = (row["id"] as! String).hasPrefix("dialogue:")
                let title = playback ? ("已播放", "Played") : ("选择记录", "Choice record")
                row["entityId"] = entity
                row["entityName"] = name
                row["name"] = zh ? title.0 : title.1
                row["englishName"] = title.1
                row["hostId"] = id
                row["hostName"] = text[0]
                row["content"] = playback ? text : []
                row["_search"] = [search]
            }
            for index in indices[key] ?? [] { present(&result[index]) }
            if !saved.contains(key), var field = try narrative.absentPlayback(id, state: state) {
                present(&field)
                absent.append(field)
            }
        }
        return result + absent
    }
}
