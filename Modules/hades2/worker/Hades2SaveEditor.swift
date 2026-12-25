import Foundation

/// Hades II's existing Host consumes entity pages and typed action/change receipts.
/// Core remains the sole owner of workspace identity, staged edits and installation.
extension WorkerSave where Codec == Hades2SaveCodec {
    /// A workspace keeps the shapes it was opened with until it closes.
    func hades2(_ command: String, params: SaveObject) throws -> SaveObject {
        let baseline = editor.contractBaseline(params)
        let core = command == "save_editor_open" ? params["contract"] != nil : baseline != nil
        return try core ? contractReply(command, params: params, baseline: baseline) : moduleReply(command, params: params)
    }

    /// Which file a request may select. Both reply shapes apply this first.
    func admitSelection(_ command: String, _ params: SaveObject) throws {
        // An explicit null selection must not open the default live profile, and
        // choosing a target never changes what the workspace was read from.
        if ["source", "target", "snapshotId"].contains(where: { params[$0] is NSNull })
            || command == "save_editor_target" && (params["source"] != nil || params["snapshotId"] != nil) {
            throw WorkerFailure("invalid_request", "hades2.saveEditor.error.invalidQuery")
        }
    }

    func moduleReply(_ command: String, params: SaveObject) throws -> SaveObject {
        if command.hasPrefix("core.save.") { return try dispatch(command, params: params) }
        var input = params
        if input["language"] == nil { input["language"] = "zh-CN" }
        switch command {
        case "save_editor_stage", "save_editor_unstage":
            guard let id = input["entryId"] as? String, !id.isEmpty else {
                throw WorkerFailure("invalid_request", "hades2.saveEditor.error.invalidMutation")
            }
            fallthrough
        case "save_editor_query", "save_editor_detail", "save_editor_review", "save_editor_cancel":
            guard let language = input["language"] as? String, language == "en" || language == "zh-CN" else {
                throw WorkerFailure("invalid_request", "hades2.saveEditor.error.invalidQuery")
            }
        default: break
        }
        try admitSelection(command, input)
        switch command {
        case "save_editor_inventory", "save_editor_close",
             "save_editor_preview_recovery", "save_editor_confirm_recovery":
            return try dispatch(command, params: input)
        case "save_editor_open", "save_editor_target":
            // Only a default open binds the same live slot. In particular an
            // explicitly chosen backup has no target until the player picks one.
            if command == "save_editor_open", input["source"] == nil, input["target"] == nil {
                let inventory = try dispatch("save_editor_inventory", params: input)
                if let key = inventory["defaultSource"] as? [String: String] {
                    input["source"] = key
                    let targets = inventory["targets"] as! [SaveObject]
                    if targets.contains(where: { $0["rootId"] as? String == key["rootId"]
                        && $0["relativePath"] as? String == key["relativePath"] }) {
                        input["target"] = key
                    }
                }
            }
            var result = try dispatch(command, params: input)
            let source = result["source"] as! [String: String]
            let path = source["relativePath"]!
            result["profile"] = Hades2SaveCodec.identity(path)!.profile
            result["relativePath"] = path
            result["domains"] = Hades2SaveCodec.projectedDomains
            result["coverage"] = Hades2SaveCodec.discoveryCoverage
            result["pendingCount"] = (result.removeValue(forKey: "review") as! SaveObject)["count"]
            return result
        case "save_editor_detail" where (input["entryId"] as? String)?.hasPrefix("investigate:") == true:
            // Investigation observes the pinned source, not a validated write candidate.
            return try dispatch(command, params: input) { codec, document, generation, _ in
                guard input["baselineGeneration"] as? String == generation else {
                    throw WorkerFailure("invalid_request", "hades2.saveEditor.error.typedLuaConflict")
                }
                var row = try codec.investigationDetail(input["entryId"] as! String, file: document.file,
                                                        language: input["language"] as! String)
                row["baselineGeneration"] = generation
                return row
            }
        case "save_editor_detail":
            return try dispatch(command, params: input, detail: { original, generation, candidate in
                guard input["baselineGeneration"] as? String == generation else {
                    throw WorkerFailure("invalid_request", "hades2.saveEditor.error.typedLuaConflict")
                }
                guard let id = input["entryId"] as? String else { throw Hades2SaveAdvanced.invalid }
                let browser = Hades2SaveAdvanced(zh: input["language"] as? String == "zh-CN")
                var row = try browser.detail(id, original: original.file) { try candidate().file }
                row["baselineGeneration"] = generation
                return row
            })
        case "save_editor_query":
            return try dispatch(command, params: input) { codec, document, generation, pendingCount in
                guard input["baselineGeneration"] as? String == generation else {
                    throw WorkerFailure("invalid_request", "hades2.saveEditor.error.typedLuaConflict")
                }
                var page = try codec.project(document.file, params: input, pendingCount: pendingCount,
                                             language: input["language"] as! String)
                page["baselineGeneration"] = generation
                return page
            }
        case "save_editor_stage", "save_editor_unstage", "save_editor_cancel",
             "save_editor_review", "save_editor_apply":
            break
        default:
            throw WorkerFailure("invalid_request", "hades2.saveEditor.error.invalidQuery")
        }

        // Resolve typed values from the same pinned source as Core's edits,
        // never from a display page (there can be more than 200 gift rows).
        return try dispatch("save_editor_query", params: input) { codec, document, generation, _ in
            guard input["baselineGeneration"] as? String == generation else {
                throw WorkerFailure("invalid_request", "hades2.saveEditor.error.typedLuaConflict")
            }
            do { return try transaction(command, input, codec, document, generation) }
            catch let conflict as Hades2SaveArcana.Conflict {
                throw conflict.failure(.init(codec.text, input["language"] as! String))
            }
        }
    }

    private func transaction(_ command: String, _ params: SaveObject, _ codec: Hades2SaveCodec,
                             _ document: Hades2SaveCodec.Document, _ baseline: String) throws -> SaveObject {
        var input = params
        let language = input["language"] as! String
        if command == "save_editor_apply" {
            // Local, unsubmitted text drafts never enter Core's staged batch.
            // Named scalar writes preserve all other scalar paths.
            guard let drafts = (input.removeValue(forKey: "draftEntryIds") ?? [String]()) as? [String],
                  drafts.allSatisfy({ !$0.isEmpty }) else {
                throw WorkerFailure("invalid_request", "hades2.saveEditor.error.invalidMutation")
            }
            let ordinary = drafts.filter { !$0.hasPrefix("questClaim:") }
            let rows = try codec.stagedRows(document, entryIDs: ordinary, generation: baseline, language: language)
            var editable = Set(rows.filter { $0["editable"] as! Bool }.map { Data(($0["id"] as! String).utf8) })
            // Unresolvable, unsubmitted local drafts only lose continuity.
            // Pending claims are independently validated by Core's Apply.
            for id in drafts where id.hasPrefix("questClaim:") {
                if let claim = try? Hades2SaveReward(id, file: document.file, source: codec.rewardSources()) {
                    editable.insert(Data(claim.id.utf8))
                }
            }
            var continuous = drafts.filter { editable.remove(Data($0.utf8)) != nil }
            codec.semanticDrafts = rows.filter { $0["domain"] as? String != "advanced" }
            codec.mainDrafts = continuous.filter { $0.hasPrefix("advanced:") }
            codec.equipmentDrafts = continuous.filter(Hades2SaveEquipment.owns)
            var result = try dispatch(command, params: input)
            // Deletions shift only their own vector. A format switch
            // moves top-level header fields, not payload or name IDs.
            let replacedHeader = codec.payloadChanges.contains { $0.vector == .header }
            for row in rows where row["domain"] as? String == "advanced" {
                if row["id"] as? String == Hades2SaveAdvanced.rootID {
                    if codec.rootBatch != nil { continuous.removeAll { $0 == Hades2SaveAdvanced.rootID } }
                    continue
                }
                if replacedHeader, let id = row["id"] as? String, id.hasPrefix(#"save-container:["header""#) {
                    continuous.removeAll { $0 == id }
                    continue
                }
                let raw = row["rawId"] as! String
                if let vector = row["vector"] as? Hades2SaveAdvanced.PayloadEdit.Vector {
                    // A :new draft loses its key on installation, replacement or
                    // compaction. A format shift changes only the vector's own ID.
                    let position = row["appendAt"] as? Int
                    let installed = position.map { key in
                        codec.payloadChanges.contains { $0.vector == vector && $0.appendAt == key }
                    } ?? false
                    switch vector {
                    case .header: continue
                    case .names:
                        guard installed || codec.compactedNames != nil || (position == nil && codec.formatSource != nil)
                            else { continue }
                    case .extras:
                        guard installed || codec.payloadChanges.contains(where: {
                            ($0.vector == .extras && $0.appendAt == nil) || ($0.after == nil && $0.indices.count == 1)
                        }) else { continue }
                    }
                } else if let path = row["payloadIndices"] as? [Int] {
                    let id = row["id"] as! String
                    let key = (row["newKey"] as? Hades2SaveAdvanced.Key)?.lookup
                    let missing = path[0] == 0 ? !codec.mainDrafts.contains(id) : key.map { key in
                        codec.payloadChanges.contains { $0.indices == path && $0.member?.key == key }
                    } ?? false
                    let replaced = key == nil && codec.rootBatch?.leaves.contains { $0.indices == path } == true
                    guard missing || replaced || codec.payloadChanges.contains(where: {
                        $0.invalidatesDraft(at: path, absent: key != nil)
                    }) else { continue }
                } else if let key = Int(raw) {
                    guard let removed = codec.compactedNames?.key, key >= removed else { continue }
                } else {
                    guard let header = codec.formatSource?.header,
                          header.scalarRanges[raw]!.lowerBound >= header.cosmeticsSlot.lowerBound else { continue }
                }
                continuous.removeAll { $0 == row["id"] as! String }
            }
            result["continuousDraftEntryIds"] = continuous.filter {
                !codec.discardedDrafts.contains(Data($0.utf8)) && codec.removedInteractions[$0] == nil && (!Hades2SaveEquipment.owns($0) || codec.equipmentDrafts.contains($0))
            }
            return result
        }
        var verb = command
        if command == "save_editor_stage", let id = input["entryId"] as? String, id.hasPrefix("dialogueReset:") {
            guard input["operation"] as? String == "set", saveBool(input["value"]) == false else {
                throw Hades2SaveSources.invalid("Save Editor dialogue reset requires an explicit false value.")
            }
            let name = String(id.dropFirst("dialogueReset:".count))
            // Installed evidence cannot turn an unknown ID into a native reset;
            // keep that specific refusal even if the installation is unavailable.
            guard Hades2SaveNarrative.storyIDs.contains(Data(name.utf8)) else {
                throw Hades2SaveDialogueReset.Denial.notResettable.failure
            }
            guard let source = try? codec.rewardSources() else { throw Hades2SaveDialogueReset.Denial.sourceUnavailable.failure }
            guard source.resetTargets.contains(Data(name.utf8)) else { throw Hades2SaveDialogueReset.Denial.notResettable.failure }
            _ = try Hades2SaveDialogueReset.resolve(name, Hades2SaveDialogueReset.capture(document.file)).mapError(\.failure).get()
            input["value"] = Hades2SaveDialogueReset.Intent(sourceHash: source.verifiedStoryHash)
        }
        if command == "save_editor_stage", let id = input["entryId"] as? String,
           Hades2SaveHistory.owns(id) || Hades2SaveNarrative.Entry(id) != nil {
            let rows = try codec.stagedRows(document, entryIDs: [id], generation: baseline, language: language)
            guard let row = rows.first else {
                throw WorkerFailure("invalid_request", "hades2.saveEditor.error.invalidMutation")
            }
            let edit = try Hades2SaveHistory.Edit(row: row, operation: input["operation"] as? String,
                                                  input: input["value"])
            // Compare validated numbers before a zero counter becomes a
            // physical deletion. An absent history zero still creates a key.
            if saveBool(row["beforePresent"]) != false, let before = row["value"] as? NSNumber,
               let after = input["value"] as? NSNumber, saveBool(before) == nil, before.isEqual(after) {
                verb = "save_editor_unstage"
            } else { input["value"] = edit }
            input["operation"] = "set"
        }
        // Map membership commands to the same physical child ID as Review,
        // revision and Unstage. Only additions may refer to a missing slot.
        if command == "save_editor_stage", let op = input["operation"] as? String,
           op == "addMembership" || op == "removeMembership" {
            let adding = op == "addMembership"
            let browser = Hades2SaveAdvanced(zh: language == "zh-CN")
            let invalid = WorkerFailure("invalid_request", "hades2.saveEditor.error.typedLuaMutation")
            guard let id = input["entryId"] as? String,
                  let owner = try? browser.resolve(id, original: document.file),
                  (owner.row["mutationKinds"] as! [String]).contains(op),
                  let member = input["value"] as? SaveObject, let key = member["key"] as? SaveObject,
                  let typed = try? Hades2SaveAdvanced.Key(component: key), !adding || member["value"] != nil
            else { throw invalid }
            let root = id == Hades2SaveAdvanced.rootID
            guard !root || Hades2SaveAdvanced.independent([typed]) else { throw invalid }
            let parent = root ? [] : owner.path
            let container = !root && id.hasPrefix("save-container:")
            let row: SaveObject
            if container, owner.path == [.text("payload")] || owner.path == [.text("header"), .text("notable_lua_data")] {
                guard case .number(let number) = typed.lookup, let position = Int(exactly: number), position > 0,
                      adding == (position > owner.value.entries.count) else { throw invalid }
                row = browser.physical(owner.path, adding ? nil : position - 1, .integer(NSNumber(value: position)),
                                       .null, false, container: true)
            } else if adding {
                row = browser.physical(parent, nil, typed, .null, false, container: container)
            } else {
                // Resolve again through the ordinary physical child path below.
                // A duplicate key or ambiguous parent never authorizes a write.
                guard let index = owner.value.entries.firstIndex(where: {
                    Hades2SaveAdvanced.Key($0.key) == typed.lookup
                }) else { throw invalid }
                row = browser.physical(parent, index, .init(owner.value.entries[index].key), .null, false,
                                       container: container)
            }
            input["entryId"] = row["id"]
            input["operation"] = adding ? "set" : "unset"
            input["value"] = adding ? member["value"] : nil
        }
        if command == "save_editor_stage", let id = input["entryId"] as? String,
           id.hasPrefix("save-container:") || id.hasPrefix("advanced:") {
            guard let operation = input["operation"] as? String,
                  let row = try codec.stagedRows(document, entryIDs: [id], generation: baseline, language: language).first,
                  (row["operations"] as! [String]).contains(operation)
                else { throw WorkerFailure("invalid_request", "hades2.saveEditor.error.typedLuaMutation") }
            if row["newKey"] != nil, (row["mainPath"] as? [Hades2SaveAdvanced.Key])?.count == 1,
               params["entryId"] as? String == id {
                // Only a root membership command creates this physical ID.
                // A later direct request can revise an existing staged action.
                let current = try dispatch("save_editor_review", params: input)
                guard (current["actions"] as! [SaveObject]).contains(where: { $0["id"] as? String == id }) else {
                    throw WorkerFailure("invalid_request", "hades2.saveEditor.error.typedLuaMutation")
                }
            }
            if row["payloadValue"] != nil {
                var edit = try Hades2SaveAdvanced.PayloadEdit(row: row, operation: operation, input: input["value"])
                if id == Hades2SaveAdvanced.rootID {
                    _ = try dispatch("save_editor_detail", params: input, detail: { _, _, candidate in
                        let effective = try candidate().file.values[0]
                        try edit.planRoot(effective: effective, previous: codec.rootBatch?.leaves ?? [])
                        return [:]
                    })
                }
                if edit.unchanged {
                    let prior = try dispatch("save_editor_review", params: input)
                    let raw = Hades2SaveAdvanced.RawPaths(edit.rootLeaves ?? [edit])
                    for action in prior["actions"] as! [SaveObject] {
                        let id = action["id"] as! String
                        if id.hasPrefix("dialogueReset:") {
                            try Hades2SaveDialogueReset.check(String(id.dropFirst("dialogueReset:".count)), raw: raw)
                        } else if id.hasPrefix("gift:") {
                            try Hades2SaveGift(id, in: document.file).checkOwners(raw)
                        } else if id.hasPrefix("questClaim:") {
                            try Hades2SaveReward(id, file: document.file, source: codec.rewardSources()).check(raw)
                        }
                    }
                    verb = "save_editor_unstage"
                } else { input["value"] = edit }
            } else {
                let edit = try Hades2SaveAdvanced.HeaderEdit(row: row, header: document.file.header,
                                                             operation: operation, input: input["value"])
                if edit.unchanged { verb = "save_editor_unstage" }
                else { input["value"] = edit }
            }
        }
        if command == "save_editor_stage", let id = input["entryId"] as? String, Hades2SaveEquipment.owns(id) {
            guard let row = try codec.stagedRows(document, entryIDs: [id], generation: baseline, language: language).first
                else { throw Hades2SaveEquipment.invalid }
            let edit = try Hades2SaveEquipment.Edit(row, input["operation"] as? String, input["value"])
            if Hades2SaveEquipment.same(row["value"]!, edit.value) { verb = "save_editor_unstage" }
            else { input["value"] = edit }
            input["operation"] = "set"
        }
        if command == "save_editor_stage", let id = input["entryId"] as? String, id.hasPrefix("card:") {
            guard input["operation"] as? String == "set",
                  let row = try codec.stagedRows(document, entryIDs: [id], generation: baseline, language: language).first
                else { throw Hades2SaveArcana.invalid }
            let edit = try Hades2SaveArcana.Edit(row, input["value"])
            if edit.unchanged { verb = "save_editor_unstage" }
            else { input["value"] = edit }
        }
        if command == "save_editor_stage", let id = input["entryId"] as? String, id.hasPrefix("questClaim:") {
            guard input["operation"] as? String == "set", let grant = saveBool(input["value"]) else {
                throw Hades2SaveSources.invalid("Reward intent requires a boolean.")
            }
            let field = try Hades2SaveReward(id, file: document.file, source: codec.rewardSources())
            // Compare against the baseline, not the CashedOut flag another direct edit may set.
            if grant == field.before { verb = "save_editor_unstage" }
            else { input["value"] = Hades2SaveReward.Stage(grant: grant, evidence: field.policy) }
        }
        var reset: Hades2SaveQuest?
        if command == "save_editor_stage", let id = input["entryId"] as? String,
           id.hasPrefix("quest:") || id.hasPrefix("questObservation:") {
            guard let field = try Hades2SaveQuest(id, state: document.file.gameState()) else {
                throw WorkerFailure("invalid_request", "hades2.saveEditor.error.invalidMutation")
            }
            if try field.unchanged(input["operation"] as? String, input["value"]) {
                // A baseline selection withdraws this one intent, even if a different
                // staged status would itself change the completion flag.
                verb = "save_editor_unstage"
                reset = field
            }
            input["operation"] = "set"
        }
        // Module-specific mutations above have already become Core operations.
        if verb == "save_editor_stage", !["set", "unset", "append"].contains(input["operation"] as? String ?? "") {
            throw WorkerFailure("invalid_request", "hades2.saveEditor.error.invalidMutation")
        }
        codec.review = (language, [], [])
        let review = try dispatch(verb, params: input)
        let pending = review["actions"] as! [SaveObject]
        if let reset, reset.ownsGrantPath, pending.contains(where: { $0["id"] as? String == "questClaim:" + reset.name }) {
            throw Hades2SaveReward.conflict
        }
        let ids = pending.map { $0["id"] as! String }.filter { !$0.hasPrefix("gift:") && !$0.hasPrefix("questClaim:") }
        var fields = try codec.stagedRows(document, entryIDs: ids.filter { !$0.hasPrefix("quest:") },
                                          generation: baseline, language: language)
        if fields.contains(where: { $0["domain"] as? String == "dialogue" }), let source = try? codec.rewardSources() {
            codec.sceneIndex.describeChanges(&fields, source: source, language: language)
        }
        lazy var labels = Hades2SaveQuest.Titles(codec.text, language)
        var changes = [SaveObject]()
        var gifts = [Hades2SaveGift.Change]()
        var claims = [Hades2SaveReward]()
        var quests = [(Int, Hades2SaveQuest)]()
        var actions = try pending.map { action -> SaveObject in
            let id = action["id"] as! String
            let row: SaveObject
            if id.hasPrefix("quest:"), let field = try Hades2SaveQuest(id, state: document.file.gameState()) {
                quests.append((changes.count, field))
                row = field.row(labels)
            } else if id.hasPrefix("questClaim:") {
                let field = try Hades2SaveReward(id, file: document.file, source: codec.rewardSources())
                claims.append(field)
                row = field.row(codec.text, language)
            } else if id.hasPrefix("gift:") {
                let gift = try Hades2SaveGift(id, in: document.file)
                gifts.append(.init(field: gift, amount: action["value"] as! Int))
                row = gift.row(codec.text, language: language)
            } else {
                guard let field = fields.first(where: { ($0["id"] as! String).utf8.elementsEqual(id.utf8) }) else {
                    throw WorkerFailure("invalid_request", "hades2.saveEditor.error.typedLuaConflict")
                }
                row = field
            }
            let operations = (row["mutationKinds"] ?? row["operations"]) as! [String]
            let header = action["value"] as? Hades2SaveAdvanced.HeaderEdit
            var change: SaveObject = ["id": id, "domain": row["domain"]!, "rawId": row["rawId"]!,
                "operation": operations == ["setEnum"] ? "setEnum" : action["operation"]!,
                "before": row["value"] ?? row["displayValue"]!, "after": header?.after ?? action["value"]!]
            let payload = action["value"] as? Hades2SaveAdvanced.PayloadEdit
            if let payload {
                let projected = payload.rootLeaves == nil ? payload.after : codec.rootBatch?.value
                let before = Hades2SaveAdvanced.typed(payload.before), after = Hades2SaveAdvanced.typed(projected ?? .null)
                change["before"] = Hades2SaveAdvanced.PayloadEdit.display(before)
                change["after"] = Hades2SaveAdvanced.PayloadEdit.display(after)
                changes.append(change)
                change["beforePresent"] = !payload.adding
                change["afterPresent"] = payload.after != nil
                change["typedBefore"] = before
                change["typedAfter"] = after
                change["typedValue"] = after
                let display = payload.after == nil ? before : after
                change["valueType"] = display["encoding"] as? String == "base64" ? "binary" : display["luaType"]
                change["warning"] = row["warning"]
            } else { changes.append(change) }
            if let present = row["beforePresent"] {
                change["beforePresent"] = present
                change["afterPresent"] = true
            }
            if let header {
                change["beforePresent"] = true
                let removed = header.after is NSNull
                change["afterPresent"] = !removed
                change["typedBefore"] = ["luaType": row["valueType"]!, "value": row["displayValue"]!]
                change["typedAfter"] = (header.after as? SaveObject) ??
                    ["luaType": removed ? "nil" : row["valueType"]!, "value": header.after]
                change["typedValue"] = change["typedAfter"]
                change["warning"] = row["warning"]
            }
            change["entryId"] = id
            change["entityId"] = row["entityId"] ?? "entry:" + id
            change["entityName"] = row["entityName"] ?? row["name"]
            change["mutationKinds"] = operations
            for field in ["name", "englishName", "valueType"] where change[field] == nil { change[field] = row[field] }
            change["constraints"] = row["constraints"] ?? SaveObject()
            change["choices"] = row["choices"] ?? [String]()
            change["choiceNames"] = row["choiceNames"] ?? [String: String]()
            change["choiceDescriptions"] = row["choiceDescriptions"] ?? SaveObject()
            change["content"] = row["content"] ?? [String]()
            change["hostName"] = row["hostName"] ?? NSNull()
            change["effects"] = [SaveObject]()
            return change
        }
        let resetAuthority = actions.contains { ($0["id"] as! String).hasPrefix("dialogueReset:") }
            ? Hades2SaveDialogueReset.capture(document.file) : nil
        if let resetAuthority {
            for i in actions.indices {
                let id = actions[i]["id"] as! String
                guard id.hasPrefix("dialogueReset:") else { continue }
                let name = String(id.dropFirst("dialogueReset:".count))
                let plan = try Hades2SaveDialogueReset.resolve(name, resetAuthority).mapError(\.failure).get()
                let links = plan.effects(zh: language == "zh-CN")
                changes += links.map(\.raw)
                actions[i]["effects"] = links.map(\.localized)
            }
        }
        for (i, field) in quests where !ids.contains(field.completionID) {
            if let (raw, localized) = field.effect(actions[i]["after"] as! String,
                    title: actions[i]["name"] as! String, zh: language == "zh-CN") {
                changes.append(raw)
                actions[i]["effects"] = [localized]
            }
        }
        var copy = document.file
        for receipt in try Hades2SaveReward.project(claims, in: &copy) {
            changes.append(receipt.effect)
            let index = actions.firstIndex { $0["id"] as? String == receipt.claim.id }!
            actions[index]["effects"] = (actions[index]["effects"] as! [SaveObject]) + [receipt.localized(codec.text, language)]
        }
        for effect in codec.review!.arcana {
            let index = actions.firstIndex { $0["id"] as? String == effect.owner } ?? (actions.count - 1)
            changes.append(effect.raw)
            actions[index]["effects"] = (actions[index]["effects"] as! [SaveObject]) + [effect.localized]
        }
        let totals = try Hades2SaveGift.totals(gifts)
        for total in totals.sorted(by: { $0.owner.resource.utf8.lexicographicallyPrecedes($1.owner.resource.utf8) }) {
            guard var effect = total.effect() else { continue }
            changes.append(effect)
            let resource = total.owner.resource
            let title = codec.text?.index(language: language).displayNames[resource] ?? resource
            effect["name"] = (BackendFiles.localizedText("hades2.worker.saveEditor.gift.resource.total", language)) + title
            let index = actions.firstIndex { ($0["id"] as! String).utf8.elementsEqual(total.owner.id.utf8) }!
            actions[index]["effects"] = (actions[index]["effects"] as! [SaveObject]) + [effect]
        }
        for effect in codec.review!.equipment {
            let index = actions.firstIndex { $0["id"] as? String == effect.owner } ?? (actions.count - 1)
            changes.append(effect.raw)
            actions[index]["effects"] = (actions[index]["effects"] as! [SaveObject]) + [effect.localized]
        }
        if let header = codec.formatSource?.header,
           let index = actions.firstIndex(where: {
               $0["domain"] as? String == "advanced" && $0["rawId"] as? String == "game_version"
           }) {
            var effect: SaveObject = ["id": "linked:save-container:cosmetics_points", "domain": "advanced",
                "rawId": "cosmetics_points", "operation": "set", "name": BackendFiles.localizedText("hades2.worker.saveAdvanced.cosmetics.points", "en"),
                "before": header.cosmetics.map { $0 as Any } ?? NSNull(),
                "after": header.cosmetics == nil ? 0 : NSNull() as Any]
            changes.append(effect)
            effect["name"] = BackendFiles.localizedText("hades2.worker.saveEditor.cosmetics.points.format.field", language)
            actions[index]["effects"] = [effect]
        }
        return ["baselineGeneration": baseline, "count": changes.count, "changes": changes,
                "physicalChangeCount": changes.count, "actionCount": actions.count,
                "actions": actions, "effectCount": changes.count - actions.count]
    }
}
