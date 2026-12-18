import Foundation

extension SelectedWorkerAdapter {
    static func helper(_ mode: String) -> Int32 {
        do {
            switch mode {
            case "investigation-evidence": try checkInvestigation()
            case "reward-evidence": try checkRewards()
            #if HADES2_HISTORY_VISITS
            case "history-visits": try Hades2HistoryVisitProbe.exercise()
            case "history-work": try Hades2HistoryVisitProbe.profile(WorkerConfiguration.base)
            case "history-lookups": try Hades2HistoryVisitProbe.lookups(WorkerConfiguration.base)
            #endif
            default: return 64
            }
            return 0
        } catch { fputs("Save evidence probe failed: \(error)\n", stderr); return 1 }
    }

    private static func checkRewards() throws {
        let base = WorkerConfiguration.base
        let game = base.appendingPathComponent("native-game")
        let manifest = try BackendFiles.json(Data(contentsOf: WorkerConfiguration.manifestURL))
        let installation = Hades2Installation.selected(bundle: game, text: Hades2InstalledText(game: game))
        var reads = [String: Int]()
        let codec = Hades2SaveCodec(installation: installation, manifest: manifest) { url in
            reads[url.lastPathComponent, default: 0] += 1
            return FileManager.default.contents(atPath: url.path)
        }
        let file = try Hades2SaveDocument(Data(contentsOf: base.appendingPathComponent("saves/Profile1.sav")))
        let page = try codec.project(file, params: ["domain": "quests", "search": "Quest", "limit": 200], pendingCount: 0, language: "en")
        let items = page["items"] as! [SaveObject]
        precondition(items.filter { ($0["id"] as! String).hasPrefix("questClaim:") }.count == Hades2SaveCodec.questIDs.count)
        let expected = ["QuestData.lua", "StoryResetData.lua", "ResourceData.lua", "ResourceLogic.lua", "QuestLogLogic.lua"]
        precondition(reads == Dictionary(uniqueKeysWithValues: expected.map { ($0, 1) }), "each quest must share one source capture")
        let capture = Result { try codec.rewardSources() }
        for language in ["en", "zh-CN"] {
            var called = [String]()
            let rows = try Hades2SaveReward.rows(file: file, source: capture, language: language, search: true) { requested in
                called.append(requested)
                return ["QuestHelpDora": "title-" + requested, "GiftPoints": "resource-" + requested]
            }
            precondition(called == [language], "reward labels must load once, in the displayed language")
            let dora = rows.first { $0["id"] as? String == "questClaim:QuestHelpDora" }!
            precondition(dora["entityName"] as? String == "title-" + language)
            precondition((dora["reason"] as! String).contains("resource-" + language))
        }
    }

    private static func checkInvestigation() throws {
        let base = WorkerConfiguration.base
        let manifest = try BackendFiles.json(Data(contentsOf: WorkerConfiguration.manifestURL))
        let source = try Hades2SaveSources(game: base.appendingPathComponent("native-game"),
                                           reference: Hades2SaveSources.reference(in: manifest)!)
        let ambiguous = try Hades2SaveDocument(Data(contentsOf: base.appendingPathComponent("saves/Profile1.sav")))
        let baseline = try Hades2SaveDocument(Data(contentsOf: base.appendingPathComponent("investigation-baseline.sav")))
        var scenes = Hades2SaveScenes()
        let rows = try scenes.present(ambiguous, source: source, search: "Nemesis", language: "zh-CN")
        let speech = rows.filter { $0["id"] as? String == "speech:/VO/Nemesis_0407" }
        precondition(speech.count == 1)
        let row = speech[0]
        precondition(row["blockReasonCode"] as? String == "ambiguousOwner" && row["editable"] as? Bool == false)
        precondition(row["name"] as? String == "语音记录 · 我的父亲回来了" && row["englishName"] as? String == "Speech history · My father has returned")
        precondition(row["entityId"] as? String == "person:Nemesis")

        let context: SaveObject = ["sourceStatus": "available", "sourceIdentity": source.verifiedStoryHash]
        for language in ["en", "zh-CN"] {
            for (search, filter) in [("", "all"), ("Nemesis", "all"), ("我的父亲", "all"), ("Nemesis", "recorded"),
                                     ("Nemesis", "notRecorded"), ("NemesisOnlyLocalizationEvent01", "unknown")] {
                func page(_ offset: Int, _ limit: Int) -> (items: [SaveObject], total: Int) {
                    var built = [String]()
                    let result = scenes.investigation(file: baseline, language: language, source: context, resetTargets: source.resetTargets,
                                                      search: search, filter: filter, offset: offset, limit: limit,
                                                      didProjectRow: { built.append($0) })
                    precondition(built == result.items.map { $0["rawId"] as! String }, "summarized rows outside the requested page")
                    return result
                }
                let all = page(0, 200)
                precondition(all.items.count == all.total)
                for offset in [0, 1, all.total + 1] {
                    let small = page(offset, 1)
                    precondition(small.total == all.total)
                    precondition(small.items.map { $0["rawId"] as! String } == all.items.dropFirst(offset).prefix(1).map { $0["rawId"] as! String })
                }
            }
        }
    }
}
