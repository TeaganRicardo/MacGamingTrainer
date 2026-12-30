import Foundation

func saveProvider() throws {
    func checkEntityPagination() {
        func row(_ id: String, _ name: String, entity: String? = nil, title: String? = nil,
                 value: Any = 1, editable: Bool = true, aliases: [String] = []) -> [String: Any] {
            var row: [String: Any] = [
                "id": id, "domain": "resources", "rawId": id, "name": name, "englishName": name,
                "value": value, "editable": editable, "_search": aliases,
            ]
            row["entityId"] = entity
            row["entityName"] = title
            return row
        }
        func ids(_ rows: [[String: Any]]) -> [String] { rows.map { $0["id"] as! String } }
        func fields(_ owner: [String: Any]) -> [[String: Any]] { owner["items"] as! [[String: Any]] }

        let ownerFields = (0..<112).map { index in
            row(String(format: "field:%03d", index), "Field \(index)", entity: "person:Nemesis",
                title: "Nemesis", aliases: index == 111 ? ["复仇女神"] : [])
        }
        let rows = ownerFields + [row("resource:MetaCurrency", "Zeus Ashes", aliases: ["灰烬"])]
        // Pages count owners, never individual fields, even above the former 100-field boundary.
        let (total, first) = Hades2SaveEntityPage.group(rows, search: "", offset: 0, limit: 1)
        precondition(total == 2 && ids(first) == ["person:Nemesis"], "first owner page")
        precondition(ids(fields(first[0])) == ids(ownerFields), "first page split or reordered the 112 owner fields")
        let (nextTotal, second) = Hades2SaveEntityPage.group(rows, search: "", offset: 1, limit: 1)
        precondition(nextTotal == 2 && ids(second) == ["entry:resource:MetaCurrency"], "second owner page")
        precondition(ids(fields(second[0])) == ["resource:MetaCurrency"], "wrong second-page field")

        for search in ["复仇女神", "nemesis field 111"] {
            let (matches, found) = Hades2SaveEntityPage.group(rows, search: search, offset: 0, limit: 1)
            precondition(matches == 1 && ids(found) == ["person:Nemesis"], search)
            precondition(ids(fields(found[0])) == ids(ownerFields), "search split or reordered the 112 owner fields")
        }
        for search in ["ash", "灰烬"] {
            let (matches, found) = Hades2SaveEntityPage.group(rows, search: search, offset: 0, limit: 20)
            precondition(matches == 1 && ids(found) == ["entry:resource:MetaCurrency"], search)
        }
        precondition(Hades2SaveEntityPage.group(rows, search: "nemesis absentword", offset: 0, limit: 10).0 == 0)

        for (hidden, search) in [(row("resource:GiftPoints", "Nectar", value: 0), "nectar"),
                                 (row("dialogue:Example", "Played dialogue", value: true, editable: false), "played")] {
            precondition(Hades2SaveEntityPage.group([hidden], search: "", offset: 0, limit: 10).0 == 0)
            precondition(Hades2SaveEntityPage.group([hidden], search: search, offset: 0, limit: 10).0 == 1)
        }
        let duplicateTitles = [row("b", "Shared", entity: "weapon:Torch", title: "Same"),
                               row("a", "Shared", entity: "weapon:Dagger", title: "Same")]
        let (_, grouped) = Hades2SaveEntityPage.group(duplicateTitles, search: "same", offset: 0, limit: 10)
        precondition(ids(grouped) == ["weapon:Dagger", "weapon:Torch"], "display labels merged or reordered stable IDs")
        precondition(grouped.flatMap(fields).count == 2)

        let ranked = [row("cross", "A", aliases: ["silver", "莲花"]),
                      row("alias", "B", aliases: ["SILVER 莲花 bloom"]),
                      row("inside", "C Silver 莲花"),
                      row("prefix", "Silver 莲花 D"), row("exact", "Silver 莲花"),
                      row("split", "E", aliases: ["sil", "ver 莲花"])]
        let (_, matches) = Hades2SaveEntityPage.group(ranked, search: "silver 莲花", offset: 0, limit: 10)
        precondition(ids(matches) == ["exact", "prefix", "inside", "alias", "cross"].map { "entry:" + $0 })
        let (rankedTotal, middle) = Hades2SaveEntityPage.group(ranked, search: "silver 莲花", offset: 2, limit: 2)
        precondition(rankedTotal == 5 && ids(middle) == ["entry:inside", "entry:alias"])
        precondition(matches.flatMap(fields).allSatisfy { $0["_search"] == nil && $0["chineseName"] == nil })
    }

    checkEntityPagination()


    func checkHecateRelationshipLabels() {
        let hecate = "NPC_Hecate_01"
        let storyHecate = "NPC_Hecate_Story_01"
        precondition(Hades2SaveRelationshipLabels.conversations.isSuperset(of: [hecate, storyHecate]))
        precondition(Hades2SaveRelationshipLabels.special[hecate] == ["SpecialInteractSalute"])
        func names(_ language: String, _ actor: String, _ action: String? = nil) -> [String: String] {
            var source = """
            { Id = "\(hecate)" DisplayName = "\(actor)" }
            { Id = "\(storyHecate)" DisplayName = "\(actor)" }
            """
            if let action { source += "\n{ Id = \"NPCUseTextSpecial\" DisplayName = \"\(action)\" }" }
            return Hades2TextIndex(language: language, sources: [("Fields.sjson", Data(source.utf8))]).displayNames
        }
        let en = names("en", "Hecate", "Moon Greeting")
        let cn = names("zh-CN", "赫卡忒", "月下问候")
        let enWithoutAction = names("en", "Hecate")
        let cnWithoutAction = names("zh-CN", "赫卡忒")
        for chinese in [false, true] {
            let labels = Hades2SaveRelationshipLabels(en: en, cn: cn, zh: chinese)
            let normal = labels.counter(hecate, special: false, entities: true).row
            let salute = labels.counter(hecate, special: true, entities: true).row
            let story = labels.counter(storyHecate, special: false, entities: true).row
            precondition(normal["id"] as? String == "interaction:NPC_Hecate_01")
            precondition(salute["id"] as? String == "specialInteraction:NPC_Hecate_01")
            precondition(story["id"] as? String == "interaction:NPC_Hecate_Story_01")
            precondition(normal["name"] as? String == (chinese ? "对话次数 · 赫卡忒" : "Conversations · Hecate"))
            precondition(salute["name"] as? String == (chinese ? "月下问候次数 · 赫卡忒" : "Moon Greeting count · Hecate"))
            precondition(salute["englishName"] as? String == "Moon Greeting count · Hecate")
            let fallback = Hades2SaveRelationshipLabels(en: enWithoutAction, cn: cnWithoutAction, zh: chinese)
                .counter(hecate, special: true, entities: true).row
            precondition(fallback["name"] as? String == (chinese ? "致意次数 · 赫卡忒" : "Salute count · Hecate"))
            precondition(fallback["englishName"] as? String == "Salute count · Hecate")
            for query in ["hecate salute", "赫卡忒 致意"] {
                let (total, entities) = Hades2SaveEntityPage.group([normal, fallback, story], search: query, offset: 0, limit: 1)
                precondition(total == 1 && entities[0]["id"] as? String == "person:Hecate", query)
            }
            precondition(normal["path"] as? [String] == ["GameState", "NPCInteractions", hecate])
            precondition(salute["path"] as? [String] == ["GameState", "SpecialInteractRecord", hecate])
            precondition(normal["hostId"] as? String == hecate && salute["hostId"] as? String == hecate)
            precondition(story["hostId"] as? String == storyHecate)
            precondition(normal["hostName"] as? String == (chinese ? "三岔路口与往事" : "Crossroads & memories"))
            precondition(story["hostName"] as? String == (chinese ? "捉迷藏与终局" : "Hide-and-seek & finale"))
            for query in ["hecate moon greeting", "赫卡忒 月下问候", "赫卡忒 捉迷藏"] {
                let (total, entities) = Hades2SaveEntityPage.group([normal, salute, story], search: query, offset: 0, limit: 1)
                precondition(total == 1 && entities[0]["id"] as? String == "person:Hecate", query)
            }
        }
    }

    checkHecateRelationshipLabels()

    let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let provider = Hades2SaveProvider { id, language in
        switch id {
        case "Home", "Location_Home": return language == "en" ? "The Crossroads" : "三岔路口"
        case "Location_BiomeF": return language == "en" ? "Erebus" : "厄瑞玻斯"
        default: return nil
        }
    }
    var results = [[String: Any]]()
    for path in try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() {
        let home = root.appendingPathComponent(path)
        var files = [SaveFile]()
        for id in try FileManager.default.contentsOfDirectory(atPath: home.path).sorted() {
            let folder = home.appendingPathComponent(id)
            for name in try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() {
                files.append(SaveFile(key: SaveKey(rootID: id, relativePath: name), url: folder.appendingPathComponent(name)))
            }
        }
        let local = files.filter { $0.key.rootID == "main" }
        let resolved = try provider.resolve(roots: ["main": home.appendingPathComponent("main")], declared: local)
        precondition(resolved == local.map(\.key), "Save resolution changed declared membership for \(path)")
        let key = Hades2SaveProvider.defaultSource(files)
        let snapshot = provider.describeSnapshot(files: local, createdAt: CommandLine.arguments[2])
        results.append(["source": key?.identity as Any, "snapshot": snapshot as Any])
    }
    FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: results))
}
