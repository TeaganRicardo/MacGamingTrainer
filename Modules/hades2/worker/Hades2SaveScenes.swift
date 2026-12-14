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
        #"|\b(Id|Event|DisplayName)\s*=\s*"((?:\\.|[^"\\])*)"|(\bId(?:\s|"# + sjsonIgnored + #")*=)|[{}]"#)

    private var scenes = [Data: Scene]()
    private var lines = [String: [Data: [String]]]()
    private var events = [Data: [String]]()
    private var extras = [Data: [String]]()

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
        for (name, data) in source.sceneScripts {
            let person = name.dropFirst("NPCData_".count).prefix { $0 != "." }
            guard !person.isEmpty else { continue }
            let script = String(decoding: data.dropFirst(data.starts(with: [0xef, 0xbb, 0xbf]) ? 3 : 0), as: UTF8.self)
            scan(script, person: String(person))
        }
        for (language, data) in texts {
            if let text = String(data: data, encoding: .utf8) { read(text, language: language) }
        }
    }

    private mutating func scan(_ script: String, person: String) {
        let text = script as NSString
        var stack = [String](), cues = [String]()
        var active: Int?
        for token in Self.lua.matches(in: script, range: NSRange(location: 0, length: text.length)) {
            if token.range(withName: "table").location != NSNotFound {
                let name = text.substring(with: token.range(withName: "table"))
                if stack.last?.hasSuffix("TextLineSets") == true {
                    active = stack.count
                    cues = []
                }
                stack.append(name)
            } else if active != nil, token.range(withName: "cue").location != NSNotFound {
                cues.append(text.substring(with: token.range(withName: "cue")))
            } else if text.character(at: token.range.location) == 123 {
                stack.append("")
            } else if text.character(at: token.range.location) == 125, let name = stack.popLast(), stack.count == active {
                if !cues.isEmpty { scenes[Data(name.utf8), default: Scene(person: person)].cues += cues }
                active = nil
            }
        }
    }

    // Authored text needs every direct translation, not the first inherited
    // display label. Event aliases follow the explicit Lua cue sequence.
    private mutating func read(_ source: String, language: String) {
        let text = source as NSString
        var openings = [(start: Int, count: Int)]()
        var latestOpen = -1, idCount = 0, idOwner = -1, id = ""
        var display = (offset: -1, value: ""), alias = (offset: -1, value: "")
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
                if !event.isEmpty {
                    events[key, default: []].append(event)
                    extras[Data(event.utf8), default: []].append(id)
                }
            }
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
            var cues = [String](), content = [String](), seen = Set<Data>()
            for cue in (scene?.cues ?? []) + (extras[key] ?? []) {
                let id = Data(cue.utf8)
                guard seen.insert(id).inserted else { continue }
                cues.append(cue)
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
