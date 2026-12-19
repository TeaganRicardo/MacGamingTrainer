import Foundation

extension SelectedWorkerAdapter {
    static func helper(_ mode: String) -> Int32 {
        guard mode == "quest-reward-labels" else { return 64 }
        do {
            let base = WorkerConfiguration.base
            let game = base.appendingPathComponent("native-game")
            let manifest = try BackendFiles.json(Data(contentsOf: WorkerConfiguration.manifestURL))
            let codec = Hades2SaveCodec(installation: .selected(bundle: game, text: Hades2InstalledText(game: game)), manifest: manifest)
            let source = Result { try codec.rewardSources() }
            let file = try Hades2SaveDocument(Data(contentsOf: base.appendingPathComponent("saves/Profile1.sav")))
            for language in ["en", "zh-CN"] {
                var lookups = [String]()
                let rows = try Hades2SaveReward.rows(file: file, source: source, language: language, search: true) { requested in
                    lookups.append(requested)
                    return ["QuestHelpDora": "title-" + requested, "GiftPoints": "resource-" + requested]
                }
                precondition(lookups == [language], "reward labels must load once, in the displayed language")
                let claim = rows.first { $0["id"] as? String == "questClaim:QuestHelpDora" }!
                precondition(claim["entityName"] as? String == "title-" + language)
                precondition((claim["reason"] as! String).contains("resource-" + language))
            }
            print("hades2_reward_localization_lookup_once_per_requested_language_ok")
            return 0
        } catch {
            fputs("Quest reward label probe failed: \(error)\n", stderr)
            return 1
        }
    }
}
