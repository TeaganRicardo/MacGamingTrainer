import Foundation

/// Scalar statistics, persistent inventory balances, gift and history records, quests and offline grants.
/// A confirmed inventory edit may create Resources, never a missing GameState.
final class Hades2SaveCodec: SaveEditorCodec {
    let installation: Hades2Installation
    var text: Hades2InstalledText? { installation.text }

    var sceneIndex = Hades2SaveScenes()
    var investigationPages = Hades2InvestigationPageCache()
    private let reference: URL?
    var storyHash: String? { Hades2SaveSources.storyHash(reference) }
    var hasStoryDeclaration: Bool { storyHash != nil }
    let readInstalledSource: (URL) -> Data?
    init(installation: Hades2Installation, manifest: SaveObject,
         readInstalledSource: @escaping (URL) -> Data? = { FileManager.default.contents(atPath: $0.path) }) {
        self.installation = installation
        self.readInstalledSource = readInstalledSource
        reference = Hades2SaveSources.reference(in: manifest)
    }

    // The serial worker clears this after every dispatch, including failures.
    // One transaction sees one source observation across all Core callbacks.
    private var capture: Result<Hades2SaveSources, Error>?
    var review: (language: String, arcana: [Hades2SaveArcana.Effect], equipment: [Hades2SaveEquipment.Effect])?
    // A transition shifts header suffixes only after Apply. Review must
    // match the same physical IDs as the pinned document in both layouts.
    private(set) var formatSource: Hades2SaveDocument?
    private(set) var compactedNames: (source: Hades2SaveHeader, key: Int)?
    private var payloadSource: Hades2SaveDocument?
    private(set) var payloadChanges = [Hades2SaveAdvanced.PayloadEdit]()
    private var semanticProjection: Hades2SaveDocument?
    private(set) var rootBatch: (leaves: [Hades2SaveAdvanced.PayloadEdit], value: LuaValue)?
    var mainDrafts = [String]()
    var semanticDrafts = [SaveObject]()
    private(set) var discardedDrafts = Set<Data>()
    var equipmentDrafts = [String]()
    var removedInteractions = [String: LuaValue]()
    func finishRequest() {
        capture = nil
        review = nil
        formatSource = nil
        compactedNames = nil
        payloadSource = nil
        payloadChanges = []
        rootBatch = nil
        semanticProjection = nil
        mainDrafts = []
        semanticDrafts = []
        discardedDrafts = []
        equipmentDrafts = []
        removedInteractions = [:]
    }

    func rewardSources() throws -> Hades2SaveSources {
        if let capture { return try capture.get() }
        let result = Result { try Hades2SaveSources(installation: installation, reference: reference, read: readInstalledSource) }
        capture = result
        return try result.get()
    }

    private struct Field {
        let name: String
        let english: String
        let chinese: String
        let integer: Bool
        var resource = false
        var id: String { (resource ? "resource:" : "playerStat:") + name }
        var path: [String] { resource ? ["GameState", "Resources", name] : ["GameState", name] }
    }

    private static let fields = [
        Field(name: "GameplayTime", english: BackendFiles.localizedText("hades2.worker.saveCodec.gameplay.time.seconds", "en"), chinese: BackendFiles.localizedText("hades2.worker.saveCodec.gameplay.time.seconds", "zh-CN"), integer: false),
        Field(name: "TotalTime", english: BackendFiles.localizedText("hades2.worker.saveCodec.total.run.time.seconds", "en"), chinese: BackendFiles.localizedText("hades2.worker.saveCodec.total.run.time.seconds", "zh-CN"), integer: false),
        Field(name: "TotalRequiredEnemyKills", english: BackendFiles.localizedText("hades2.worker.saveCodec.required.enemy.kills", "en"), chinese: BackendFiles.localizedText("hades2.worker.saveCodec.required.enemy.kills", "zh-CN"), integer: true),
    ] + resourceIDs.map { Field(name: $0, english: $0, chinese: $0, integer: true, resource: true) }
    static let maxInteger = 9_007_199_254_740_991

    static func identity(_ path: String) -> (profile: String, variant: String)? {
        let name = (path as NSString).lastPathComponent
        guard let match = name.wholeMatch(of: #/(Profile[0-9]+)([._][A-Za-z0-9_-]+)?\.sav/#),
              match.2 != ".v" else { return nil }
        return (String(match.1), match.2 == nil ? "profile" : match.2 == "_Temp" ? "temp" : "variant")
    }

    private func inventoryRow(_ key: SaveKey) -> SaveObject? {
        guard let id = Self.identity(key.relativePath) else { return nil }
        var row = key.identity
        row["profile"] = id.profile
        row["variant"] = id.variant
        return row
    }

    // Preserve the existing normal editor target policy. Recovery advertises
    // its narrower target list separately and never makes a damaged file readable.
    private func inventory(_ files: [SaveFile], sources: Bool) -> [SaveObject] {
        files.compactMap { file in
            guard let row = inventoryRow(file.key) else { return nil }
            return !sources || (try? decode(file.data())) != nil ? row : nil
        }
    }

    func sources(_ files: [SaveFile]) -> [SaveObject] { inventory(files, sources: true) }
    func targets(_ files: [SaveFile]) -> [SaveObject] { inventory(files, sources: false) }
    func defaultSource(_ files: [SaveFile]) -> SaveKey? { Hades2SaveProvider.defaultSource(files) }

    func sourceSelectionFailure(_ key: SaveKey?, file: SaveFile?, in spec: SaveManagement) -> SaveFailure? {
        guard let key, Self.identity(key.relativePath) != nil,
              let root = spec.roots.first(where: { $0.id == key.rootID }),
              root.include.contains(where: { fnmatch($0, key.relativePath, FNM_PATHNAME) == 0 }) else { return nil }
        let missing = SaveFailure("save_not_found", "hades2.saveEditor.error.sourceMissing",
                                  "The selected Hades II save file was not found.")
        guard let file else { return missing }
        do {
            _ = try decode(file.data())
            return nil
        } catch let failure as SaveFailure {
            return failure
        } catch POSIXError.ENOENT {
            return missing
        } catch {
            return SaveFailure("save_unreadable", "hades2.saveEditor.error.sourceUnreadable", SaveFailure.diagnostic(for: error))
        }
    }

    func inventoryAnnotations(
        sourceFiles: [SaveFile], readableKeys: Set<SaveKey>, liveFiles: [SaveFile], snapshotID: String?, spec: SaveManagement
    ) -> SaveObject {
        let missing = Hades2SaveProvider.missingActiveSources(sourceFiles)
        let unreadable = sourceFiles.filter { !readableKeys.contains($0.key) }.map { ($0.key, Optional($0)) }
        let issueCandidates = unreadable + missing.map { ($0, nil) }
        let issues: [SaveObject] = issueCandidates.sorted {
            ($0.0.rootID, $0.0.relativePath) < ($1.0.rootID, $1.0.relativePath)
        }.compactMap { key, file in
            guard let failure = sourceSelectionFailure(key, file: file, in: spec) else { return nil }
            var row = key.identity
            row["code"] = failure.code
            row["presentation"] = failure.presentation
            return row
        }
        let recoveryTargets = liveFiles.compactMap { file -> SaveObject? in
            guard snapshotID != nil || !readableKeys.contains(file.key),
                  let row = inventoryRow(file.key), let bytes = try? file.data(),
                  (try? validateRecoveryTarget(bytes)) != nil else { return nil }
            return row
        }
        return ["sourceIssues": issues, "recoveryTargets": recoveryTargets]
    }

    func validateRecoveryTarget(_ bytes: Data) throws {
        // Even when its checksum is also stale, never replace a file declaring a newer format.
        if let version = Hades2SaveHeader.declaredVersion(bytes), !Hades2SaveHeader.versions.contains(version) {
            throw Self.unsupportedVersion
        }
        do { _ = try decode(bytes) }
        catch let failure as SaveFailure
            where failure.code == "save_checksum_mismatch" || failure.code == "save_invalid_format" { return }
        throw SaveFailure("save_target_not_damaged", "hades2.saveEditor.error.recoveryTargetHealthy",
                          "Slot recovery requires a damaged target.")
    }

    private static var unsupportedVersion: SaveFailure {
        SaveFailure("save_unsupported_format", "hades2.saveEditor.error.unsupportedVersion",
                    "Only Hades II save versions 17 and 18 are supported.")
    }

    // Only a transient candidate holds pending writes. Normalization decodes
    // a fresh baseline, so a later Apply cannot apply the same deltas twice.
    struct Document {
        var file: Hades2SaveDocument
        // Only read from the pinned original. Decode, including a verified
        // Apply, gives the next baseline its own empty record projection.
        let historyPages = Hades2SaveHistory.Pages()
        var headerEdits = [Range<Int>: Data]()
        var nameEdits = 0
        var removedName: Int?
        var payloadEdits = [Hades2SaveAdvanced.PayloadEdit]()
        var rootLeaves = [Hades2SaveAdvanced.PayloadEdit]()
        var writes = [(id: String, path: [Any], value: LuaValue?, createParent: Bool)]()
        var gifts = [Hades2SaveGift.Change]()
        var claims = [Hades2SaveReward]()
        var dialogueResets = [Hades2SaveDialogueReset]()
        var equipment = [Hades2SaveEquipment.Edit]()
        var cards = [Hades2SaveArcana.Edit]()
    }

    func decode(_ bytes: Data) throws -> Document {
        do { return try Document(file: Hades2SaveDocument(bytes)) }
        catch Hades2SaveHeader.Failure.checksum {
            throw SaveFailure("save_checksum_mismatch", "hades2.saveEditor.error.checksumMismatch",
                              "Hades II save checksum does not match.")
        } catch Hades2SaveHeader.Failure.unsupportedVersion {
            throw Self.unsupportedVersion
        } catch {
            throw SaveFailure("save_invalid_format", "hades2.saveEditor.error.invalidFormat", SaveFailure.diagnostic(for: error))
        }
    }

    func encode(_ document: Document) throws -> Data {
        var file = document.file
        let raw = Hades2SaveAdvanced.RawPaths(document.payloadEdits)
        // Equipment inserts owner tables on its first write. Interleave its
        // direct edits with cards and scalars in the same physical ID order.
        let gear = document.equipment.sorted { $0.id < $1.id }
        var pending = gear[...]
        func equipment(before id: String? = nil) throws {
            func precedes(_ edit: Hades2SaveEquipment.Edit) -> Bool {
                id.map { edit.id.utf8.lexicographicallyPrecedes($0.utf8) } ?? true
            }
            guard let next = pending.first, precedes(next) else { return }
            var purchases = try Hades2SaveEquipment.Purchases(state: file.gameState(), raw: raw)
            do {
                while let edit = pending.first, precedes(edit) {
                    try purchases.apply(edit)
                    pending.removeFirst()
                }
                try file.replaceGameState(purchases.state)
            } catch is LuaValue.Lookup { throw Hades2SaveEquipment.invalid }
        }
        let plan: Hades2SaveArcana.Plan?
        if document.cards.isEmpty { plan = nil }
        else {
            try equipment(before: "card:")
            var state = try file.gameState()
            do {
                let arcana = try Hades2SaveArcana.Plan(state, edits: document.cards, raw: raw)
                // Resolve physical linkage while Core can still roll back an
                // invalid draft. Review describes the same candidate we encode.
                if let language = review?.language {
                    let effects = try Hades2SaveArcana.review(state, .init(text, language), document.cards, arcana)
                    review?.arcana = effects
                }
                try state.assign("MetaUpgradeState", arcana.records)
                try file.replaceGameState(state)
                plan = arcana
            } catch is LuaValue.Lookup { throw Hades2SaveArcana.invalid }
        }
        for reset in document.dialogueResets {
            let scene = Data(reset.name.utf8)
            guard !document.writes.contains(where: { w in
                guard let entry = Hades2SaveNarrative.Entry(w.id) else { return false }
                return (entry.prefix == "dialogue" || entry.prefix == "dialogueChoice") && Data(entry.name.utf8) == scene
            }) else { throw Hades2SaveDialogueReset.conflict }
            try Hades2SaveDialogueReset.check(reset.name, raw: raw)
            for path in reset.removals { try file.setScalar(nil, path: path, createParent: false) }
        }
        // Python applies all direct edits in canonical ID order, then linked gifts.
        // Click order must not change the insertion order of missing Lua keys.
        for write in document.writes.sorted(by: { $0.id.utf8.lexicographicallyPrecedes($1.id.utf8) }) {
            try equipment(before: write.id)
            try file.setScalar(write.value, path: write.path, createParent: write.createParent)
        }
        try equipment()
        if !gear.isEmpty {
            let original = try document.file.gameState()
            let updated = try file.gameState()
            let labels = Hades2SaveEquipment.Labels(text, review?.language ?? "en")
            do {
                let current = try Hades2SaveEquipment.validate(updated, gear, labels)
                if review != nil {
                    review?.equipment = try Hades2SaveEquipment.review(original, current, document.equipment, labels)
                } else if !equipmentDrafts.isEmpty {
                    // Only unsubmitted drafts need fresh authority; the confirmed
                    // selectors above are already present in the candidate.
                    let rows = try Hades2SaveEquipment.rows(updated, labels, requested: equipmentDrafts)
                    equipmentDrafts = rows.filter { $0["editable"] as! Bool }.map { $0["id"] as! String }
                }
            } catch is LuaValue.Lookup { throw Hades2SaveEquipment.invalid }
        }
        // Inserting an owner in a table with duplicate siblings affects the
        // entire table. Compare the non-gift changes either side of the gifts,
        // excluding the aggregate that the gifts themselves may create.
        func checkGiftOverlap(_ before: Hades2SaveDocument) throws {
            if !document.gifts.isEmpty, try before.gameState().ambiguousChange(to: file.gameState()) {
                throw SaveFailure("invalid_request", "hades2.saveEditor.error.typedLuaConflict",
                                  "Save Editor gift quantities/aggregate and another action affect the same owner; revise or remove one intent.")
            }
        }
        try checkGiftOverlap(document.file)
        let sorted = document.gifts.sorted { $0.field.id.utf8.lexicographicallyPrecedes($1.field.id.utf8) }
        for change in sorted {
            try change.field.checkOwners(raw)
            try file.setNumber(Double(change.amount), path: change.field.path)
        }
        for total in try Hades2SaveGift.totals(sorted) {
            try total.checkContributors(raw)
            try file.setNumber(Double(total.after), path: total.path, createParent: true)
        }
        let edited = Set(document.writes.map(\.id))
        // A status owns both records even when one remains absent.
        for id in edited where id.hasPrefix("quest:") {
            let name = String(id.dropFirst("quest:".count))
            try raw.check(["GameState", "QuestStatus", name])
            try raw.check(["GameState", "QuestsCompleted", name])
        }
        for write in document.writes where write.id.hasPrefix("questObservation:QuestsCompleted:") {
            let name = write.path[2] as! String
            guard edited.contains("quest:" + name) else { continue }
            let status = try file.claimField(["GameState", "QuestStatus", name])?.text
            guard case .boolean(true)? = write.value, status == "Complete" || status == "CashedOut" else {
                throw SaveFailure("invalid_request", "hades2.saveEditor.error.typedLuaConflict",
                                  "Save Editor quest status conflicts with its explicit completion record.")
            }
        }
        if !document.claims.isEmpty {
            // Python compares physical positions for an unchanged key sequence.
            // Insertion/removal needs unique keys; otherwise the change owns
            // the whole table, just like creating that table in the first place.
            let state = try document.file.gameState()
            if try state.ambiguousChange(to: file.gameState()) {
                throw Hades2SaveReward.conflict
            }
            for write in document.writes {
                let owner = write.path[1] as! String
                guard ["QuestStatus", "QuestsCompleted", "Resources"].contains(owner) else { continue }
                guard let table = try state.child(owner) else { throw Hades2SaveReward.conflict }
                let existed = try table.child(write.path[2] as! String) != nil
                if existed != (write.value != nil), table.hasDuplicateKeys { throw Hades2SaveReward.conflict }
            }
        }
        for claim in document.claims where edited.contains("resource:" + claim.resource)
            || edited.contains("quest:" + claim.name) || edited.contains("questObservation:QuestsCompleted:" + claim.name) {
            throw Hades2SaveReward.conflict
        }
        for claim in document.claims { try claim.check(raw) }
        let afterGifts = file
        _ = try Hades2SaveReward.project(document.claims, in: &file)
        if let plan, !plan.caches.isEmpty {
            let afterClaims = try file.gameState()
            var state = afterClaims
            for (key, value) in plan.caches {
                try raw.check(["GameState", key])
                try state.assign(key, value)
            }
            if !document.claims.isEmpty, afterClaims.ambiguousChange(to: state) { throw Hades2SaveReward.conflict }
            try file.replaceGameState(state)
        }
        if !document.claims.isEmpty || plan != nil { try checkGiftOverlap(afterGifts) }
        var edits = document.headerEdits
        let header = document.file.header
        if !document.payloadEdits.isEmpty {
            if document.payloadEdits.contains(where: { $0.main }) {
                semanticProjection = file
            }
            typealias Payload = Hades2SaveAdvanced.PayloadEdit
            let slots = document.payloadEdits.filter { $0.vector == nil }
            let addedNames = try Payload.additions(document.payloadEdits, to: .names, count: header.notable.count)
            let addedExtras = try Payload.additions(document.payloadEdits, to: .extras, count: file.values.count - 1)
            let field = header.notableCountOffset
            let end = header.scalarRanges["map_name"]!.lowerBound
            if !addedNames.isEmpty {
                guard document.removedName == nil else { throw Payload.conflict }
                let count = UInt32(header.notable.count + addedNames.count).littleEndian
                edits[field..<(field + 4)] = withUnsafeBytes(of: count) { Data($0) }
                edits[end..<end] = try Payload.nameBytes(addedNames)
            }
            if !addedExtras.isEmpty {
                guard !slots.contains(where: { !$0.main && $0.indices.count == 1 && $0.after == nil }) else {
                    throw Payload.conflict
                }
                file.replaceExtras(Array(file.values.dropFirst()) + addedExtras)
            }
            for edit in document.payloadEdits where edit.appendAt == nil {
                switch edit.vector {
                case .header:
                    guard edits.isEmpty, !document.payloadEdits.contains(where: { $0.vector == .names }) else {
                        throw Payload.conflict
                    }
                    let start = header.scalarRanges["game_version"]!.lowerBound
                    edits[start..<header.payloadOffset] = try edit.headerBytes(header)
                case .names:
                    guard document.nameEdits == 0, addedNames.isEmpty else { throw Payload.conflict }
                    let names = try Payload.sequence(edit.after, in: .names)
                    let count = withUnsafeBytes(of: UInt32(names.count).littleEndian) { Data($0) }
                    edits[field..<end] = try count + Payload.nameBytes(names)
                    compactedNames = (header, 1)
                case .extras:
                    guard addedExtras.isEmpty, !slots.contains(where: { !$0.main }) else { throw Payload.conflict }
                    file.replaceExtras(try Payload.sequence(edit.after, in: .extras))
                case nil: break
                }
            }
            try Hades2SaveAdvanced.PayloadEdit.install(slots, source: document.file.values[0], in: &file)
            // A separate raw selector edit can invalidate a loadout without
            // touching any purchase bit. Validate what will actually be saved.
            if !gear.isEmpty, !raw.paths.isEmpty {
                do {
                    _ = try Hades2SaveEquipment.validate(file.gameState(), gear, .init(text, review?.language ?? "en"))
                } catch is LuaValue.Lookup { throw Hades2SaveEquipment.invalid }
            }
            payloadSource = document.file
            payloadChanges = document.payloadEdits
            if !document.rootLeaves.isEmpty { rootBatch = (document.rootLeaves, file.values[0]) }
            // A replacement severs descendant drafts even if the old
            // keys reappear. Recheck siblings in the same GameState owner:
            // a single malformed run can disable all of RunHistory.
            let affectedOwners = Set(payloadChanges.compactMap { $0.structural ? $0.mainPath?.prefix(2) : nil })
            for row in semanticDrafts {
                guard let raw = row["path"] as? [Any],
                      let path = try? raw.map({ try Hades2SaveAdvanced.Key(component: $0).lookup }) else { continue }
                let edit = payloadChanges.first { change in
                    change.mainPath.map { path.starts(with: $0) } == true
                }
                guard edit != nil || affectedOwners.contains(path.prefix(2)) else { continue }
                let id = row["id"] as! String
                guard edit?.structural != true,
                      let fields = try? stagedRows(Document(file: file), entryIDs: [id], generation: "", language: "en"),
                      fields.contains(where: { ($0["id"] as! String).utf8.elementsEqual(id.utf8) && $0["editable"] as? Bool == true })
                else { discardedDrafts.insert(Data(id.utf8)); continue }
            }
        }
        if !document.dialogueResets.isEmpty, !raw.paths.isEmpty {
            // A raw edit to an unrelated gift history can coexist, but cannot
            // turn a reset into a gift-linked scene or invalidate a companion.
            let authority = Hades2SaveDialogueReset.capture(file)
            for reset in document.dialogueResets {
                do { _ = try authority.get().plan(reset.name, requirePlayed: false) }
                catch { throw Hades2SaveDialogueReset.conflict }
            }
        }
        if !mainDrafts.isEmpty {
            let browser = Hades2SaveAdvanced(zh: false)
            mainDrafts.removeAll { (try? browser.resolve($0, original: file)) == nil }
        }
        if let key = document.removedName {
            // Removing one entry claims the entire vector; no sibling can
            // retain its original identity in this same batch.
            guard document.nameEdits == 1 else {
                throw SaveFailure("invalid_request", "hades2.saveEditor.error.typedLuaConflict",
                                  "Save Editor Advanced actions overlap; revise or remove the existing action first.")
            }
            let start = header.notableCountOffset
            edits[start..<(start + 4)] = withUnsafeBytes(of: UInt32(header.notable.count - 1).littleEndian) { Data($0) }
            compactedNames = (header, key)
        }
        if edits[header.scalarRanges["game_version"]!] != nil {
            let slot = header.cosmeticsSlot
            guard edits[slot] == nil else {
                throw SaveFailure("invalid_request", "hades2.saveEditor.error.typedLuaConflict",
                                  "Save Editor cosmetics points require Save format 0x12.")
            }
            // Python orders header fields by name, then payloads. During
            // upgrade the new cosmetics field remains nil until finalize_batch,
            // so another container edit after game_version cannot commit.
            if slot.isEmpty, document.payloadEdits.contains(where: { !$0.main }) || document.nameEdits > 0 || header.scalarRanges.contains(where: { name, range in
                name > "game_version" && edits[range] != nil
            }) {
                throw SaveFailure("invalid_request", "hades2.saveEditor.error.typedLuaMutation",
                                  "Save Editor header field must be an unsigned integer: cosmetics_points")
            }
            // A no-op selection has already withdrawn this intent. The
            // opposite format either omits the field or initializes it to 0.
            edits[slot] = slot.isEmpty ? Data(count: MemoryLayout<UInt32>.size) : Data()
            formatSource = document.file
        }
        do { return try file.encoded(headerEdits: edits) }
        catch let failure as SaveFailure where !document.payloadEdits.isEmpty {
            throw SaveFailure("invalid_request", "hades2.saveEditor.error.typedLuaMutation", failure.description)
        }
    }

    func domains(_ document: Document, language: String) -> [SaveObject] {
        [["id": "playerStats"], ["id": "resources"]]
    }

    func stagedRows(_ document: Document, entryIDs: [String], generation: String,
                    language: String) throws -> [SaveObject] {
        // Core compares semantic selectors before/after to withdraw a
        // no-op. A pending raw set/unset on that same key must not become
        // the semantic readback (or make the selector disappear).
        var document = document
        if entryIDs.contains(where: { $0.hasPrefix("advanced:") || $0 == Hades2SaveAdvanced.rootID }),
           let original = payloadSource,
           let semanticProjection, !document.file.sameSource(as: original) {
            document.file = semanticProjection
        }
        var entries = try entryIDs.contains { $0.hasPrefix("playerStat:") || $0.hasPrefix("resource:") }
            ? rows(document, language: language) : []
        if entryIDs.contains(where: { $0.hasPrefix("save-container:") || $0.hasPrefix("advanced:") }) {
            let browser = Hades2SaveAdvanced(zh: language == "zh-CN")
            let page = try browser.browse(formatSource ?? document.file, path: [["saveContainer": "header"]],
                                          search: "", offset: 0, limit: .max)
            let header = compactedNames?.source ?? document.file.header
            var selected = page.items.filter {
                $0["editable"] as! Bool && $0["valueType"] as? String != "table" && entryIDs.contains($0["id"] as! String)
            }
            for id in entryIDs where id.hasPrefix(#"save-container:["header","notable_lua_data","#) {
                guard let suffix = id.lastIndex(of: ":"), let index = Int(id[id.index(after: suffix)...]),
                      header.notable.indices.contains(index) else { continue }
                let row = browser.notableRow(index, in: header)
                if row["id"] as? String == id { selected.append(row) }
            }
            // Normalization may have compacted away even the last slot.
            // Resolve pending IDs against their original physical value.
            for id in entryIDs where id.hasPrefix(#"save-container:["payload""#) || id.hasPrefix("advanced:")
                || id == Hades2SaveAdvanced.rootID || id == #"save-container:["header"]:0"# || id.hasPrefix(#"save-container:["header","notable_lua_data"]:"#)
                || (id.hasSuffix(":new") && id.hasPrefix(#"save-container:["header","notable_lua_data","#)) {
                guard let source = try? browser.resolve(id, original: payloadSource ?? document.file),
                      source.row["editable"] as? Bool == true else { continue }
                var row = source.row
                if id == Hades2SaveAdvanced.rootID {
                    row["payloadIndices"] = [0]
                    row["mainPath"] = [Hades2SaveAdvanced.Key]()
                } else if id.hasPrefix("advanced:") {
                    row["payloadIndices"] = [0] + source.indices
                    row["mainPath"] = source.path.map(\.lookup)
                } else if source.path.first == .text("header") {
                    row["vector"] = source.path.count == 1 ? Hades2SaveAdvanced.PayloadEdit.Vector.header
                        : Hades2SaveAdvanced.PayloadEdit.Vector.names
                } else if source.path.count == 1 || (source.path.count == 2 && id.hasSuffix(":new")) {
                    row["vector"] = Hades2SaveAdvanced.PayloadEdit.Vector.extras
                } else {
                    row["payloadIndices"] = [source.indices[1] + 1] + source.indices.dropFirst(2)
                }
                if id.hasSuffix(":new") {
                    if row["vector"] != nil, case .integer(let key) = source.path.last { row["appendAt"] = key.intValue }
                    else { row["newKey"] = source.path.last }
                }
                row["payloadValue"] = source.value
                selected.append(row)
            }
            for var row in selected {
                // Advanced edits compare original typed values themselves. The decoded
                // scalar alone cannot distinguish -0 or byte-distinct Unicode.
                row["operations"] = row["mutationKinds"]
                row["displayValue"] = row.removeValue(forKey: "value")
                row["reviewUsesInput"] = true
                entries.append(row)
            }
        }
        let gear = entryIDs.filter(Hades2SaveEquipment.owns)
        if !gear.isEmpty {
            entries += try Hades2SaveEquipment.rows(document.file.gameState(), .init(text, language), requested: gear)
        }
        let cards = entryIDs.filter { $0.hasPrefix("card:") }
        if !cards.isEmpty {
            entries += try Hades2SaveArcana.rows(document.file.gameState(), labels: .init(text, language),
                                                 search: true, requested: cards)
        }
        let records = entryIDs.filter(Hades2SaveHistory.owns)
        if !records.isEmpty {
            let state = try document.file.gameState()
            let history = Hades2SaveHistory(text: text, zh: language == "zh-CN", requested: records)
            var fields = try history.rows(state)
            if records.contains(where: Hades2SaveRelationships.owns) {
                let labels = Hades2SaveRelationships(text, language: language)
                fields += try labels.counters(state, requested: records, removed: removedInteractions)
            }
            entries += fields.map { item in
                var row = item
                row["operations"] = row["editable"] as? Bool == true ? ["set"] : []
                row["displayValue"] = String(describing: row["value"]!)
                return row
            }
        }
        for id in entryIDs where id.hasPrefix("gift:") {
            // Unknown and ambiguous IDs have no semantic edit authority.
            if let gift = try? Hades2SaveGift(id, in: document.file) {
                entries.append(gift.row(text, language: language))
            }
        }
        let narrative = entryIDs.compactMap(Hades2SaveNarrative.Entry.init)
        if !narrative.isEmpty {
            let state = try document.file.gameState()
            let labels = Hades2SaveNarrative(zh: language == "zh-CN")
            entries += try narrative.compactMap { try labels.stagingRow($0, state: state) }
        }
        for id in entryIDs where id.hasPrefix("dialogueReset:") {
            let name = String(id.dropFirst("dialogueReset:".count))
            let source = try? rewardSources()
            let allowed = source?.resetTargets.contains(Data(name.utf8)) == true && (try? Hades2SaveDialogueReset.resolve(name,
                Hades2SaveDialogueReset.capture(document.file)).get()) != nil
            let state = try document.file.gameState()
            let played: Bool
            if case .boolean(true)? = try? state.child("TextLinesRecord")?.child(name) { played = true }
            else { played = false }
            var row = Hades2SaveDialogueReset.row(name, played: played, editable: allowed, zh: language == "zh-CN")
            row["operations"] = row["mutationKinds"]
            row["displayValue"] = String(played)
            entries.append(row)
        }
        let direct = entryIDs.filter { $0.hasPrefix("quest:") || $0.hasPrefix("questObservation:") }
        if !direct.isEmpty {
            let labels = Hades2SaveQuest.Titles(text, language)
            let state = try document.file.gameState()
            entries += direct.compactMap { Hades2SaveQuest($0, state: state)?.row(labels, staging: true) }
        }
        for id in entryIDs where id.hasPrefix("questClaim:") {
            let claim = try Hades2SaveReward(id, file: document.file, source: rewardSources())
            entries.append(claim.row(text, language))
        }
        return entries
    }

    func rows(_ document: Document, language: String) throws -> [SaveObject] {
        try rows(document.file, language: language)
    }

    func rows(_ document: Hades2SaveDocument, language: String) throws -> [SaveObject] {
        let english = text?.index(language: "en").displayNames ?? [:]
        let chinese = text?.index(language: "zh-CN").displayNames ?? [:]
        let balances = Result { try document.resourceBalances() }
        return try Self.fields.map { field in
            func title(_ index: [String: String], fallback: String) -> String {
                guard field.resource, let name = index[field.name], !name.isEmpty else { return fallback }
                return name
            }
            let en = title(english, fallback: field.english), zh = title(chinese, fallback: field.chinese)
            var constraints: SaveObject = ["min": 0, "integer": field.integer]
            if field.integer { constraints["max"] = Self.maxInteger }
            var row: SaveObject = [
                "id": field.id, "ownerId": "entry:" + field.id, "domain": field.resource ? "resources" : "playerStats",
                "rawId": field.name, "chineseName": zh,
                "path": field.path, "name": language == "zh-CN" ? zh : en,
                "englishName": en, "valueType": field.integer ? "integer" : "number",
                "constraints": constraints, "editable": false, "operations": [String](), "value": NSNull(),
            ]
            do {
                let observed = try field.resource ? balances.get()[field.name]?.get() : document.number(path: field.path)
                let number = observed ?? 0
                guard number.isFinite, field.resource || number >= 0, !field.integer || number.rounded() == number else {
                    throw Hades2SaveDocument.Lookup.unsupported
                }
                if field.resource { row["beforePresent"] = observed != nil }
                row["value"] = number
                row["displayValue"] = String(number)
                row["editable"] = true
                row["operations"] = ["set"]
            } catch Hades2SaveDocument.Lookup.ambiguous {
                row["ownerState"] = "ambiguous"
                row["blockReasonCode"] = "ambiguousOwner"
            } catch Hades2SaveDocument.Lookup.unsupported {
                row["ownerState"] = "unsupported"
                row["blockReasonCode"] = "unsupportedOwner"
            }
            return row
        }
    }

    func edit(_ draft: inout Document, entryID: String, operation: String, value: Any?) throws {
        if let edit = value as? Hades2SaveAdvanced.PayloadEdit {
            if let leaves = edit.rootLeaves {
                draft.rootLeaves = leaves
                draft.payloadEdits += leaves
            } else {
                draft.payloadEdits.append(edit)
            }
            return
        }
        if let edit = value as? Hades2SaveAdvanced.HeaderEdit {
            if let key = edit.notableKey {
                draft.nameEdits += 1
                if operation == "unset" { draft.removedName = key }
            }
            draft.headerEdits[edit.range] = edit.bytes
            return
        }
        if entryID.hasPrefix("quest:") || entryID.hasPrefix("questObservation:"),
           let field = try Hades2SaveQuest(entryID, state: draft.file.gameState()) {
            field.write(value, to: &draft)
            return
        }
        if let proof = value as? Hades2SaveDialogueReset.Intent {
            let name = String(entryID.dropFirst("dialogueReset:".count))
            guard let source = try? rewardSources(), source.verifiedStoryHash == proof.sourceHash,
                  source.resetTargets.contains(Data(name.utf8))
            else { throw Hades2SaveDialogueReset.Denial.sourceUnavailable.failure }
            let plan = Hades2SaveDialogueReset.resolve(name, Hades2SaveDialogueReset.capture(draft.file))
            draft.dialogueResets.append(try plan.mapError(\.failure).get())
            return
        }
        if let stage = value as? Hades2SaveReward.Stage {
            let current = try Hades2SaveReward(entryID, file: draft.file, source: rewardSources())
            guard current.policy == stage.evidence else {
                throw SaveFailure("invalid_request", "hades2.saveEditor.error.typedLuaConflict",
                                  "Save Editor staged reward source has changed; remove and stage the claim again.")
            }
            guard !current.before || stage.grant else {
                throw Hades2SaveSources.invalid("Direct quest status edits do not refund rewards.")
            }
            if stage.grant && !current.before { draft.claims.append(current) }
            return
        }
        if let gear = value as? Hades2SaveEquipment.Edit {
            draft.equipment.append(gear)
            return
        }
        if let card = value as? Hades2SaveArcana.Edit {
            draft.cards.append(card)
            return
        }
        if let record = value as? Hades2SaveHistory.Edit {
            // Two scenery IDs have no conversation. They are visible only if
            // stored; zero removes the key even though its value is raw-typed.
            // Retain the typed zero solely for this transaction's readback.
            if entryID.hasPrefix("interaction:"), Hades2SaveRelationshipLabels.storedOnly.contains(record.path[2] as! String),
               let value = record.value, Hades2SaveRelationships.removesStored(value) {
                removedInteractions[entryID] = value
                draft.writes.append((entryID, record.path, nil, false))
            } else {
                draft.writes.append((entryID, record.path, record.value, record.createParent))
            }
            return
        }
        if entryID.hasPrefix("gift:") {
            guard operation == "set", let field = try? Hades2SaveGift(entryID, in: draft.file),
                  let input = value as? NSNumber, saveBool(value) == nil,
                  let amount = Hades2SaveGift.count(input.doubleValue) else {
                throw SaveFailure.value("Expected an existing gift and an exact nonnegative Lua integer count.")
            }
            draft.gifts.append(.init(field: field, amount: amount))
            return
        }
        guard operation == "set", let field = Self.fields.first(where: { $0.id == entryID }),
              let input = value as? NSNumber, saveBool(value) == nil,
              input.doubleValue.isFinite, input.doubleValue >= 0,
              !field.integer || BackendFiles.integer(value).map({ $0 <= Self.maxInteger }) == true else {
            throw SaveFailure("invalid_request", "hades2.saveEditor.error.invalidMutation",
                              "Expected a finite nonnegative statistic or an exact Lua integer count.")
        }
        // A semantic baseline selection must leave the original sign of
        // zero untouched, even while a raw edit owns this physical field.
        if !field.resource, try draft.file.number(path: field.path) == input.doubleValue { return }
        draft.writes.append((entryID, field.path, .number(bits: input.doubleValue.bitPattern), field.resource))
    }
}

extension LuaValue {
    // A duplicate key makes structural changes own the entire table. All
    // semantic owner insertions and removals here use string keys.
    func ambiguousChange(to other: LuaValue) -> Bool {
        guard hasDuplicateKeys else { return false }
        return !entries.elementsEqual(other.entries) { left, right in
            switch (left.key, right.key) {
            case (.string(let a), .string(let b)): return a == b
            case (.string, _), (_, .string): return false
            default: return true
            }
        }
    }

    var hasDuplicateKeys: Bool {
        var names = Set<Data>(), numbers = Set<Double>(), flags = Set<Bool>()
        for (key, _) in entries {
            switch key {
            case .string(let bytes): if !names.insert(bytes).inserted { return true }
            case .number(let bits): if !numbers.insert(Double(bitPattern: bits)).inserted { return true }
            case .boolean(let value): if !flags.insert(value).inserted { return true }
            case .null, .table: preconditionFailure("Invalid decoded Lua key")
            }
        }
        return false
    }
}
