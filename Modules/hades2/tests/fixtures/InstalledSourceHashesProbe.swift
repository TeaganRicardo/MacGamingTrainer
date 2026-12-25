import Foundation

// The probe supplies only the selected path and manifest. It never discovers a
// process or selects the user's installed game.
enum WorkerConfiguration {
    static var manifestURL: URL { URL(fileURLWithPath: CommandLine.arguments[1]) }
}

struct Hades2InstalledText {
    #if NATIVE_SAVE_PROJECTION
    func index(language: String) -> Hades2TextIndex { Hades2TextIndex(language: language, sources: []) }
    func locationName(_ id: String, _ language: String) -> String? { nil }
    #endif
}

enum Hades2Installation {
    case selected(bundle: URL, text: Hades2InstalledText)

    var text: Hades2InstalledText? {
        switch self { case let .selected(_, index): return index }
    }
}

#if !NATIVE_SAVE_PROJECTION
typealias SaveObject = [String: Any]
enum Hades2SaveCodec { static let maxInteger = 9_007_199_254_740_991 }
#endif

func installedSourceHashes() throws {
    let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: WorkerConfiguration.manifestURL)) as! SaveObject
    let base = URL(fileURLWithPath: CommandLine.arguments[2])
    let game = base.appendingPathComponent("game")
    let noReset = base.appendingPathComponent("no-reset")
    let valid = base.appendingPathComponent("verified.json")
    let data = try JSONSerialization.jsonObject(with: Data(contentsOf: valid)) as! SaveObject
    let files = data["owners"] as! [String: [String: [String: String]]]
    let story = files["storyReset"]!["files"]!["StoryResetData.lua"]!
    let expected = files["questRewardOwners"]!["files"]!
    let staged = Hades2SaveSources.reference(in: manifest)!
    let expectedResource = WorkerConfiguration.manifestURL.deletingLastPathComponent().resolvingSymlinksInPath()
        .appendingPathComponent("hades2.installed_source_hashes.json")
    precondition(staged == expectedResource, "the declaration, not the source layout, chooses the resource")
    precondition(Hades2SaveSources.storyHash(staged) == CommandLine.arguments[3])
    let packResources = ["hades2.installed_source_hashes.json"]
    let pack: SaveObject = ["packSchemaVersion": 1, "resources": packResources, "appResources": []]
    precondition(Hades2SaveSources.reference(in: pack) == staged)
    precondition(Hades2SaveSources.reference(in: ["packSchemaVersion": 1, "resources": packResources + packResources]) == nil)
    precondition(Hades2SaveSources.reference(in: ["packSchemaVersion": 1, "resources": [], "appResources": manifest["appResources"]!]) == nil)
    precondition(Hades2SaveSources.reference(in: ["appResources": []]) == nil)
    let declarations = manifest["appResources"] as! [SaveObject]
    precondition(Hades2SaveSources.reference(in: ["appResources": declarations + declarations]) == nil)
    precondition(Hades2SaveSources.reference(in: ["appResources": [
        ["source": "@supportedBuild/installed_source_hashes.json", "destination": "../outside.json"]
    ]]) == nil)

    func reject<T>(_ label: String, _ message: String, _ body: () throws -> T) throws {
        do {
            _ = try body()
            fatalError("Accepted unverifiable evidence: " + label)
        } catch let failure as SaveFailure {
            precondition(failure.description.contains(message), "\(label): \(failure.description)")
        }
    }

    precondition(Hades2SaveSources.storyHash(valid) == story)
    try reject("supported-game mismatch", "Unverified StoryResetData") {
        try Hades2SaveSources(game: game, reference: staged)
    }
    try reject("missing story file", "Unverified StoryResetData") {
        try Hades2SaveSources(game: noReset, reference: valid)
    }
    let sources = try Hades2SaveSources(game: game, reference: valid)
    precondition(sources.resetTargets.isEmpty)
    let resetScript = """
        Other = { TextLines = { "NotOurOwner" } }
        StoryResetData = {
            Nested = { TextLines = { "NestedOwner" } },
            TextLines = { "HecatePostTrueEnding01", -- "CommentedOut",
                --[=[ "BlockComment", ]=]
                'HecatePostEpilogue01'; { "NestedItem" }, factory("Dynamic"), ["Alias"] = "NotAnItem",
            },
            Other = { "NotTextLines" },
        }
        """
    let verified = Set(["HecatePostTrueEnding01", "HecatePostEpilogue01"].map { Data($0.utf8) })
    precondition(Hades2SaveSources.resetNames(resetScript) == verified)
    precondition(Hades2SaveSources.resetNames(resetScript + "\nStoryResetData = {}").isEmpty)
    precondition(Hades2SaveSources.resetNames("StoryResetData = { TextLines = {'A'}, TextLines = {'B'} }").isEmpty)
    precondition(Hades2SaveSources.resetNames("Other = { StoryResetData = { TextLines = {'Nested'} } }").isEmpty)
    precondition(Hades2SaveSources.resetNames("function unused() StoryResetData = { TextLines = {'Nested'} } end").isEmpty)
    precondition(Hades2SaveSources.resetNames(resetScript + "\nStoryResetData.TextLines = {}").isEmpty)
    let reward = try sources.reward(for: "QuestCatchFish")
    precondition(reward.resource == "MetaCurrency" && reward.amount == 7 && reward.ignoreLast)
    precondition(reward.callbackPaths.isEmpty && reward.evidence["owners"] == expected)

    try reject("missing reward declaration", "no verified supported-build source hashes") {
        try Hades2SaveSources(game: game, reference: base.appendingPathComponent("missing-reward.json"))
            .reward(for: "QuestCatchFish")
    }
    try reject("wrong reward digest", "do not match their verified source capture") {
        try Hades2SaveSources(game: game, reference: base.appendingPathComponent("wrong-reward.json")).reward(for: "QuestCatchFish")
    }
    for owner in expected.keys.sorted() {
        try reject("missing " + owner, "incomplete supported-build source hashes") {
            try Hades2SaveSources(game: game, reference: base.appendingPathComponent("omitted-" + owner + ".json"))
                .reward(for: "QuestCatchFish")
        }
    }
    let invalid = ["missing", "malformed", "no-owners", "empty-files", "bad-digest", "absent-owner",
                   "wrong-story-owner", "path-in-file-name"]
    for label in invalid {
        let reference = base.appendingPathComponent(label + ".json")
        precondition(Hades2SaveSources.storyHash(reference) == nil, label)
        try reject(label, "supported source declaration") {
            try Hades2SaveSources(game: game, reference: reference).reward(for: "QuestCatchFish")
        }
    }
    #if NATIVE_SAVE_PROJECTION
    try checkSaveProjection(manifest: manifest, base: base, game: game, noReset: noReset, staged: staged, valid: valid)
    #endif
    print("hades2_installed_source_hashes_ok")
}

#if NATIVE_SAVE_PROJECTION
private func checkSaveProjection(manifest: SaveObject, base: URL, game: URL, noReset: URL,
                                 staged: URL, valid: URL) throws {
    let original = try Data(contentsOf: base.appendingPathComponent("source.sav"))
    func make(_ path: URL) -> Hades2SaveCodec {
        Hades2SaveCodec(installation: .selected(bundle: path, text: Hades2InstalledText()), manifest: manifest)
    }
    let codec = make(game)
    let document = try codec.decode(original).file
    let expected = Hades2SaveSources.storyHash(staged)!
    for (label, instance) in [("mismatch", codec), ("missing", make(noReset))] {
        let page = try instance.project(document, params: ["domain": "investigate"], pendingCount: 0, language: "en")
        let provenance = page["sourceProvenance"] as! SaveObject
        precondition(page["sourceStatus"] as? String == label)
        precondition(provenance["expectedStoryResetSHA256"] as? String == expected)
        precondition(provenance["storyResetVerification"] as? String == label)
    }

    let supported = try Data(contentsOf: staged)
    let invalid = ["missing", "malformed", "no-owners", "empty-files", "bad-digest", "absent-owner",
                   "wrong-story-owner", "path-in-file-name"]
    for label in invalid {
        let bad = base.appendingPathComponent(label + ".json")
        if let bytes = try? Data(contentsOf: bad) { try bytes.write(to: staged) }
        else { try FileManager.default.removeItem(at: staged) }
        codec.finishRequest()
        let entities = try codec.project(document, params: ["domain": "entities", "limit": 200],
                                         pendingCount: 0, language: "en")
        precondition(entities["nativeEvidenceUnavailable"] as? Bool == true, label)
        precondition((entities["entities"] as! [SaveObject]).contains {
            $0["id"] as? String == "entry:resource:MetaCurrency"
        }, label)
        let arcana = try codec.project(document, params: ["domain": "arcana"], pendingCount: 0, language: "en")
        precondition(arcana["nativeEvidenceUnavailable"] as? Bool == true, label)
        let row = (arcana["items"] as! [SaveObject]).first { $0["id"] as? String == "card:ChanneledCast:Level" }!
        precondition(row["value"] as? Int == 2, label)
        var draft = try codec.decode(original)
        let edit = try Hades2SaveArcana.Edit(row, 3)
        try codec.edit(&draft, entryID: edit.id, operation: "set", value: edit)
        precondition(draft.cards.count == 1, label)
        let edited = try codec.decode(codec.encode(draft)).file
        let level = try edited.number(path: ["GameState", "MetaUpgradeState", "ChanneledCast", "Level"])
        precondition(level == 3, label)
        do {
            _ = try codec.project(document, params: ["domain": "investigate"], pendingCount: 0, language: "en")
            fatalError("Investigation accepted missing evidence: " + label)
        } catch let failure as WorkerFailure {
            precondition(failure.presentation == "hades2.saveEditor.error.evidenceUnavailable", label)
        }
        do {
            _ = try Hades2SaveReward("questClaim:QuestCatchFish", file: document, source: codec.rewardSources())
            fatalError("Quest claim accepted missing evidence: " + label)
        } catch let failure as SaveFailure {
            precondition(failure.presentation == "hades2.saveEditor.error.evidenceUnavailable", label)
        }
    }
    try Data(contentsOf: valid).write(to: staged)
    codec.finishRequest()
    let recovered = try codec.project(document, params: ["domain": "entities"], pendingCount: 0, language: "en")
    precondition(recovered["nativeEvidenceUnavailable"] as? Bool == false)
    try supported.write(to: staged)
    let saved = try Data(contentsOf: base.appendingPathComponent("source.sav"))
    precondition(saved == original)
}
#endif
