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

    mutating func present(_ rows: [SaveObject], source: Hades2SaveSources, search: String, language: String) -> [SaveObject] {
        let saved = Set(rows.compactMap { row -> Data? in
            guard (row["id"] as! String).hasPrefix("dialogue:"), let name = row["rawId"] as? String else { return nil }
            return Data(name.utf8)
        })
        guard !saved.isEmpty else { return rows }
        refresh(source)
        let zh = language == "zh-CN"
        let words = search.folding(options: .caseInsensitive, locale: nil).split(whereSeparator: \.isWhitespace)
        return rows.map { row in
            guard row["domain"] as? String == "dialogue", let id = row["rawId"] as? String else { return row }
            let identity = Data(id.utf8)
            let scene = scenes[identity]
            guard saved.contains(identity), scene != nil || extras[identity] != nil else { return row }
            var terms = [id]
            func label(_ person: String, _ locale: String) -> String {
                lines[locale]?[Data(("NPC_" + person + "_01").utf8)]?.first ?? person
            }
            if let person = scene?.person {
                terms += [person, "NPC_" + person + "_01", label(person, "en"), label(person, "zh-CN")]
            }
            var content = [String](), seen = Set<Data>()
            for cue in (scene?.cues ?? []) + (extras[identity] ?? []) {
                let key = Data(cue.utf8)
                guard seen.insert(key).inserted else { continue }
                terms.append(cue)
                terms += lines["en"]?[key] ?? []
                terms += lines["zh-CN"]?[key] ?? []
                terms += events[key] ?? []
                content += lines[language]?[key] ?? []
            }
            let corpus = terms.joined(separator: " ").folding(options: .caseInsensitive, locale: nil)
            guard words.allSatisfy({ corpus.utf8.contains($0.utf8) }) else { return row }
            var result = row
            result["_search"] = [search]
            // An Event annotation alone is searchable even after script removal,
            // but cannot identify the playback owner or assign an NPC.
            guard let scene, !content.isEmpty else { return result }
            let playback = (row["id"] as! String).hasPrefix("dialogue:")
            let title = playback ? ("已播放", "Played") : ("选择记录", "Choice record")
            result["entityId"] = "person:" + scene.person
            result["entityName"] = label(scene.person, language)
            result["name"] = zh ? title.0 : title.1
            result["englishName"] = title.1
            result["hostId"] = id
            result["hostName"] = Hades2TextRendering.clean(content[0])
            result["content"] = playback ? content.map(Hades2TextRendering.clean) : []
            return result
        }
    }
}
