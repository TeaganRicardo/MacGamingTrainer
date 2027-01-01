import Foundation

/// A declared choice is bound to what the resident actually reported, not a
/// later lookup of a same-named door, facility, reward or run trait.
enum Hades2PackScenes {
    typealias Control = WorkbenchState.Control
    typealias Choice = WorkbenchState.Choice
    typealias Text = WorkbenchState.Text
    static let families = ["flora", "mining", "digging", "shades", "fishing"]
    private static let traitCommands = ["set_trait_level", "set_trait_rarity", "set_trait_remaining_uses", "expire_trait", "remove_trait", "advance_trait_lifecycle"]
    private static let unavailable = Text("host.workbench.unavailable")
    private static func fields(_ v: BackendValue?) -> BackendFields { Hades2PackWorkbench.object(v) }
    private static func rows(_ v: BackendValue?) -> [BackendFields] { Hades2PackWorkbench.rows(v) }
    private static func text(_ v: BackendValue?) -> String? { Hades2PackWorkbench.string(v).flatMap { $0.isEmpty ? nil : $0 } }
    private static func localized(_ key: String, _ language: String, _ args: [String] = []) -> String { BackendFiles.localizedText(key, language, args) }
    private static func names(_ title: (String) -> String) -> [String: String] { Dictionary(uniqueKeysWithValues: ["en", "zh-CN"].map { ($0, title($0)) }) }
    static func description(_ row: BackendFields) -> [String: String]? {
        let source = fields(row["officialDescription"])
        var result: [String: String] = [:]
        for language in ["en", "zh-CN"] {
            let own = fields(source[language]), other = language == "en" ? "zh-CN" : "en"
            let chosen = own.isEmpty ? fields(source[other]) : own
            guard var message = text(chosen["text"]) else { continue }
            if own.isEmpty { message = localized(language == "en" ? "hades2.description.officialChinese" : "hades2.description.officialEnglish", language) + "\n" + message }
            if chosen["unavailableValues"] == .bool(true) { message += "\n\n" + localized("hades2.description.contextUnavailable", language) }
            result[language] = message
        }
        return result.isEmpty ? nil : result
    }
    private static func probability(_ value: BackendValue?) -> Control {
        let observed = value == .null || value?.number.map({ (0...100).contains($0) }) == true ? value : nil
        return .init(value: observed, issue: observed == nil ? unavailable : nil, readback: .init(kind: .setting))
    }
    private static func scope(_ target: BackendFields, ready: Bool, absent: String) -> Control {
        let token = ready && target["available"] == .bool(true) ? text(target["scopeToken"]) : nil
        return .init(issue: token == nil ? .init(text(target["reason"]) ?? absent) : nil, binding: token.map { ["scopeToken": .string($0)] })
    }
    private static func action(_ evidence: BackendFields, reason: String, button: Text? = nil, latched: Bool? = nil) -> Control {
        .init(issue: evidence.isEmpty ? .init(reason) : nil, binding: evidence.isEmpty ? nil : ["selectionEvidence": .object(evidence)], button: button, latched: latched)
    }
    private static func native(_ command: String, params: BackendFields, generation: String?, prior: BackendValue? = nil) -> BackendValue {
        .object(["command": .string(command), "params": .object(params), "generation": generation.map(BackendValue.string) ?? .null, "prior": prior ?? .null])
    }
    static func project(_ state: BackendFields, ready: Bool) -> [String: Control] {
        var c: [String: Control] = [:]
        let overrides = fields(state["gatheringProbabilities"]), gathering = fields(state["gatheringTargets"])
        for family in families {
            let suffix = family.prefix(1).uppercased() + family.dropFirst()
            c["gathering" + suffix] = probability(state["gatheringProbabilities"] == nil ? nil : overrides[family] ?? .null)
            c["generate" + suffix] = scope(fields(gathering[family]), ready: ready, absent: "hades2.gathering.unavailable.scene")
        }
        c["chaosGateProbability"] = probability(state["chaosGateProbability"])
        c["generateChaosGate"] = scope(fields(state["chaosGateTarget"]), ready: ready, absent: "hades2.chaosGate.unavailable.scene")
        c.merge(facilityControls(state, ready: ready)) { _, value in value }
        c.merge(world(state, ready: ready)) { _, value in value }
        c.merge(catalog(state, ready: ready)) { _, value in value }
        c.merge(traits(state, ready: ready)) { _, value in value }
        return c
    }
    private static func facilityControls(_ state: BackendFields, ready: Bool) -> [String: Control] {
        var c: [String: Control] = [:]
        var facilities: [Choice] = [], targets: BackendFields = [:]
        if ready { for row in rows(state["facilityChoices"] ?? state["facilityOptions"]) {
            guard let id = text(row["id"]), let label = text(row["labelKey"]) else { continue }
            let token = text(row["scopeToken"])
            facilities.append(.init(id: id, title: .init(label), detail: text(row["reason"]).map { [.init($0)] }, enabled: token != nil, help: description(row)))
            if let token { targets[id] = native("generate_chamber_facility", params: ["facility": .string(id), "scopeToken": .string(token)], generation: text(state["catalogGeneration"])) }
        } }
        c["facilityChoice"] = .init(choices: facilities, selected: facilities.first(where: { $0.enabled == true }).map { .string($0.id) })
        c["generateChamberFacility"] = action(targets, reason: text(state["facilityReason"]) ?? "hades2.facility.empty")
        return c
    }
    static func isReady(_ state: BackendFields) -> Bool {
        state["connected"] == .bool(true) && state["status"] == .string("ready")
            && state["hasCurrentRuntimeObservations"] != .bool(false) && state["runtimeOutcomeUnknown"] != .bool(true)
            && text(state["catalogGeneration"]) != nil
    }
    static func project(_ state: BackendFields) -> [String: Control] {
        project(state, ready: isReady(state))
    }
    static func parameters(_ command: String, params: [String: Any], current: BackendFields) throws -> (String, [String: Any]) {
        let stale = WorkerFailure("stale_action", "host.workbench.unavailable")
        guard isReady(current) else { throw stale }
        // Validate against the same control as the visible menu without
        // rebuilding other directories such as all traits for a pickup.
        let row: String, selector: String, controls: [String: Control]
        switch command {
        case "generate_chamber_facility":
            row = "generateChamberFacility"; selector = "facility"
            controls = facilityControls(current, ready: true)
        case "apply_world_exit", "apply_world_occurrence":
            row = command == "apply_world_exit" ? "applyWorldExit" : "applyNextOccurrence"
            selector = command == "apply_world_exit" ? "selection" : "target"
            controls = world(current, ready: true)
        case "spawn_reward":
            switch params["packGroup"] as? String {
            case "olympian": row = "spawnOlympian"
            case "pickup": row = "spawnPickup"
            case "special": row = "spawnSpecial"
            default: throw WorkerFailure("invalid_request", "hades2.error.selectReward")
            }
            selector = "selection"
            controls = catalog(current, ready: true)
        default:
            guard traitCommands.contains(command) else { throw stale }
            row = command; selector = "subject"
            controls = traits(current, ready: true)
        }
        guard let id = params[selector] as? String, let supplied = params["selectionEvidence"] as? [String: Any], let original = supplied[id] as? [String: Any],
              let expected = fields(controls[row]?.binding?["selectionEvidence"])[id],
              let typed = try? original.mapValues(BackendValue.init), BackendValue.object(typed).sameWireIdentity(as: expected),
              let nativeCommand = original["command"] as? String, var args = original["params"] as? [String: Any] else { throw stale }
        if command == "apply_world_exit", params["doorToken"] as? String != args["doorToken"] as? String { throw stale }
        switch command {
        case "set_trait_level":
            guard let target = BackendFiles.integer(params["targetLevel"]), let level = BackendFiles.integer(args["expectedLevel"]), target > level, target <= 999_999 else { throw stale }
            args["targetLevel"] = target
        case "set_trait_rarity":
            guard let rarity = params["rarity"] as? String, let options = (original["prior"] as? [String: Any])?["availableRarities"] as? [String], options.contains(rarity), rarity != args["expectedRarity"] as? String else { throw stale }
            args["rarity"] = rarity
        case "set_trait_remaining_uses":
            guard let target = BackendFiles.integer(params["targetRemainingUses"]), (1...999_999).contains(target), Double(target) != BackendFiles.number(args["expectedRemainingUses"]) else { throw stale }
            args["targetRemainingUses"] = target
        default: break
        }
        return (nativeCommand,args)
    }
    private static func roomName(_ id: String, _ kind: String = "", _ language: String) -> String {
        if id == "current" { return localized("hades2.worldActions.currentRoom", language) }
        if let name = BackendFiles.localizedTextIfPresent("hades2.worldActions.room." + id, language) { return name }
        if let name = BackendFiles.localizedTextIfPresent("hades2.worldActions.route." + (kind.isEmpty ? id : kind), language) { return name }
        guard let separator = id.firstIndex(of: "_") else { return localized("hades2.worldActions.unknownTarget", language) }
        let role = String(id[id.index(after: separator)...].prefix(while: { !$0.isNumber }))
        let title = BackendFiles.localizedTextIfPresent("hades2.worldActions.roomRole." + role, language) ?? localized("hades2.worldActions.roomRole.unknown", language)
        guard let region = BackendFiles.localizedTextIfPresent("hades2.worldActions.region." + id[..<separator], language) else { return title }
        return localized("hades2.worldActions.regionalRoom", language, [region,title])
    }
    private static func rewardName(_ id: String, _ catalog: [BackendFields], _ language: String) -> String {
        if let name = BackendFiles.localizedTextIfPresent("hades2.worldActions.god." + id, language) { return name }
        let builtIn = ["Story":"hades2.worldActions.route.story", "Shop":"hades2.worldActions.route.shop", "Boon":"hades2.worldActions.boonReward"]
        if let key = builtIn[id] { return localized(key, language) }
        if let name = BackendFiles.localizedTextIfPresent("hades2.reward." + id, language) { return name }
        return catalog.first { $0["id"] == .string(id) }.flatMap { text($0[language == "en" ? "englishName" : "name"]) } ?? localized("hades2.worldActions.unknownReward", language)
    }
    private static let gods: Set<String> = ["AphroditeUpgrade", "ApolloUpgrade", "AresUpgrade", "DemeterUpgrade", "HephaestusUpgrade",
                                            "HeraUpgrade", "HermesUpgrade", "HestiaUpgrade", "PoseidonUpgrade"]
    private static func world(_ state: BackendFields, ready: Bool) -> [String: Control] {
        let world = fields(state["worldActions"]), catalog = rows(state["rewards"] ?? state["boons"]), generation = text(state["catalogGeneration"])
        let available = ready && fields(state["capabilities"])["worldActions"] == .bool(true)
        var doors: [Choice] = [], choices: [Choice] = [], evidence: BackendFields = [:]
        if available { for exit in rows(world["exits"]).sorted(by: { ($0["ordinal"]?.number ?? 0) < ($1["ordinal"]?.number ?? 0) }) {
            guard let door = text(exit["doorToken"]) else { continue }
            let heldRoom = text(exit["roomName"]) ?? "", heldKind = text(exit["roomKind"]) ?? "", held = text(exit["reward"])
            let wheel = exit["exitKind"] == .string("shipWheel")
            let holds = Dictionary(uniqueKeysWithValues: ["en", "zh-CN"].map { language -> (String, [String]) in
                let reward = held.map { rewardName($0, catalog, language) } ?? localized("hades2.worldActions.noReward", language)
                if wheel { return (language, [reward]) }
                let implied = held == "Empty" || held == "Story" && heldKind == "story" || held == "Shop" && heldKind == "shop"
                return (language, [roomName(heldRoom, heldKind, language)] + (implied ? [] : [reward]))
            })
            func described(_ reward: String?) -> [String: String]? {
                reward.flatMap { id in catalog.first { $0["id"] == .string(id) } }.flatMap(description)
            }
            doors.append(.init(id: door, names: names { language in
                let ordinal = String(Int(exit["doorOrdinal"]?.number ?? exit["ordinal"]?.number ?? 0))
                if wheel { let key = "hades2.worldActions.shipWheel"; return BackendFiles.localizedTextIfPresent(key + "." + (text(exit["wheelSide"]) ?? ""), language) ?? localized(key, language) }
                else if exit["exitKind"] == .string("cageReward"), let slot = exit["slotIndex"]?.number { return localized("hades2.worldActions.exitRewardSlot",language,[ordinal,String(Int(slot))]) }
                return localized("hades2.worldActions.exitNumber",language,[ordinal])
            }, detailNames: holds, help: described(held)))
            let targets = rows(exit["targets"]), rooms = targets.filter { $0["kind"] == .string("roomCategory") }, rewards = targets.filter { $0["kind"] == .string("reward") }
            let lease = fields(exit["activeLease"]), leaseRoom = text(lease["room"]), leaseReward = text(lease["reward"]), leaseToken = text(lease["leaseToken"])
            func current(_ room: String) -> Bool { room == "current" || room == text(exit["roomName"]) || room == text(exit["roomKind"]) }
            // Names the game does not have can collide. Then the identity of the room or reward tells them apart.
            func unnamed(_ room: String) -> Bool {
                room != "current" && ["room.", "route."].allSatisfy { BackendFiles.localizedTextIfPresent("hades2.worldActions." + $0 + room, "en") == nil }
            }
            func roomNames(_ room: String) -> [String: String] {
                let own = names { roomName(room, "", $0) }
                guard unnamed(room), rooms.contains(where: { row in text(row["id"]).map { $0 != room && roomName($0, "", "en") == own["en"] } == true }) else { return own }
                return own.mapValues { $0 + " · " + room }
            }
            let unknownReward = localized("hades2.worldActions.unknownReward", "en")
            let unnamedRewards = Set(rewards.compactMap { text($0["id"]) }.filter { rewardName($0, catalog, "en") == unknownReward })
            func identity(_ room: String, _ reward: String?) -> String { "\(door.utf8.count):" + door + room + (reward.map { ">" + $0 } ?? "") }
            // Another reward for the room that the exit already holds comes first.
            let open = rooms.filter { $0["enabled"] != .bool(false) }, offered = rewards.filter { $0["enabled"] != .bool(false) }.compactMap { text($0["id"]) }
            var preferred: String?
            if let room = open.first(where: { $0["acceptsReward"] == .bool(true) && text($0["id"]).map(current) == true }).flatMap({ text($0["id"]) }),
               let reward = offered.first(where: { $0 != held }) { preferred = identity(room, reward) }
            preferred = preferred ?? open.lazy.compactMap { row -> String? in
                guard let room = text(row["id"]) else { return nil }
                if row["acceptsReward"] != .bool(true) { return identity(room, nil) }
                return offered.first.map { identity(room, $0) } ?? (room == "current" ? nil : identity(room, nil))
            }.first
            var doorChoices: [Choice] = [], installed: String?
            func add(_ room: String, _ reward: String?, allowed: Bool, any: Bool, reasons: [String]) {
                let undo = leaseToken != nil && room == leaseRoom && reward == leaseReward
                let id = identity(room, reward)
                var seen = Set<String>()
                let notes = reasons.filter { seen.insert($0).inserted }.map { code -> Text in
                    let key = "hades2.worldActions.unavailable." + code
                    return .init(BackendFiles.localizedTextIfPresent(key,"en") == nil ? "hades2.worldActions.unavailable.native_ineligible" : key)
                }
                let nested = reward != nil || any
                var choice = Choice(id:id,names:nested ? names { lang in reward.map { rewardName($0,catalog,lang) } ?? localized("hades2.worldActions.anyReward",lang) } : roomNames(room),
                    detail: allowed || undo ? nil : notes, group: door, enabled: allowed || undo, help: described(reward),
                    section: reward.map { .init(gods.contains($0) ? "hades2.worldActions.gods" : "hades2.worldActions.rewards") }, latched: undo,
                    menu: nested ? roomNames(room) : nil, warnings: (allowed || undo) && !notes.isEmpty ? notes : nil)
                if let reward, unnamedRewards.contains(reward), unnamedRewards.count > 1 { choice.detailNames = ["en": [reward], "zh-CN": [reward]] }
                choice.button = .init(undo ? "hades2.worldActions.undo" : "host.control.apply")
                doorChoices.append(choice)
                guard allowed || undo else { return }
                if undo { installed = id }
                var args: BackendFields = ["doorToken": .string(door)]
                if undo { args["leaseToken"] = .string(leaseToken!) } else { args["room"] = .string(room); args["reward"] = reward.map(BackendValue.string) }
                evidence[id] = native(undo ? "cancel_world_exit" : "apply_world_exit", params: args, generation: generation, prior: leaseToken.map(BackendValue.string))
            }
            for row in rooms { guard let room = text(row["id"]) else { continue }
                let enabled = row["enabled"] != .bool(false)
                if enabled && row["acceptsReward"] == .bool(true) {
                    if room != "current" { add(room,nil,allowed:true,any:true,reasons:[text(row["warning"])].compactMap{$0}) }
                    for rewardRow in rewards.filter({ text($0["id"]).map(gods.contains) == true }) + rewards.filter({ text($0["id"]).map(gods.contains) != true }) { guard let reward = text(rewardRow["id"]) else { continue }
                        let allowed = rewardRow["enabled"] != .bool(false)
                        let codes = allowed ? [current(room) ? text(exit["rewardWarning"]) : text(row["warning"]), text(rewardRow["warning"])].compactMap{$0}
                            : [text(rewardRow["reason"]) ?? "native_ineligible"]
                        add(room,reward,allowed:allowed,any:false,reasons:codes)
                    }
                } else { add(room,nil,allowed:enabled,any:false,reasons:[enabled ? text(row["warning"]) : text(row["reason"]) ?? "native_ineligible"].compactMap{$0}) }
            }
            if let leaseRoom, leaseToken != nil, installed == nil {
                add(leaseRoom,leaseReward,allowed:true,any:leaseReward == nil && rooms.first { text($0["id"]) == leaseRoom }?["acceptsReward"] == .bool(true),reasons:[])
            }
            let selected = installed ?? preferred
            for index in doorChoices.indices { doorChoices[index].selected = doorChoices[index].id == selected }
            choices += doorChoices
        } }
        // Door tokens come from the actual run, hero, source room and door
        // instance. Applied/cancelled plans remain separate from picker identity.
        let firstDoor = doors.first?.id, firstTarget = choices.first { $0.group == firstDoor && $0.selected == true }
        let doorOwner: BackendFields? = generation.flatMap { generation in
            guard !generation.isEmpty, !doors.isEmpty else { return nil }
            return ["generation": .string(generation),
                    "doors": .array(doors.map(\.id).sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }.map(BackendValue.string))]
        }
        var c: [String:Control] = ["worldExitDoor": .init(choices:doors,selected:firstDoor.map(BackendValue.string),selectionOwner:doorOwner), "worldExitTarget": .init(choices:choices,selected:firstTarget.map{.string($0.id)}), "applyWorldExit":action(evidence,reason:available ? "hades2.worldActions.noTarget" : "hades2.error.worldActionUnavailable")]
        let occurrence = fields(world["occurrence"]), pending = available ? text(occurrence["target"]) : nil, lease = pending == nil ? nil : text(occurrence["leaseToken"])
        var options:[Choice] = [], plans:BackendFields = [:]
        if available { for row in rows(state["occurrenceTargets"]) { guard let id = text(row["id"]), let source = text(row["sourceId"]) else { continue }; options.append(.init(id:id,title:.init("hades2.occurrence.target."+source),section:row["kind"] == .string("shop") ? .init("hades2.occurrence.shop") : row["kind"] == .string("character") ? .init("hades2.occurrence.characters") : nil)) ; if lease == nil { plans[id] = native("apply_world_occurrence",params:["target":.string(id)],generation:generation) } } }
        if let pending, let lease {
            if !options.contains(where:{$0.id==pending}) { let suffix = pending.split(separator:":").last.map(String.init) ?? pending; let key = "hades2.occurrence.target."+suffix; options.append(.init(id:pending,title:.init(BackendFiles.localizedTextIfPresent(key,"en") == nil ? "hades2.worldActions.unknownTarget" : key))) }
            let status = ["required_progression":"requiredProgression", "incompatible":"incompatible", "selected":"selected"][text(occurrence["reason"]) ?? ""] ?? "waiting"
            let index = options.firstIndex{$0.id==pending}!, badge = [Text("hades2.occurrence.badge."+status)]
            if ["requiredProgression","incompatible"].contains(status) { options[index].warnings = badge } else { options[index].detail = badge }
            options[index].help = names { localized("hades2.occurrence.status."+status,$0) }
            plans[pending] = native("cancel_world_occurrence",params:["leaseToken":.string(lease)],generation:generation)
        }
        c["worldOccurrenceTarget"] = .init(value:lease == nil ? nil : pending.map(BackendValue.string),choices:options,selected:lease == nil ? options.first.map{.string($0.id)} : nil,inputEnabled:lease == nil)
        c["applyNextOccurrence"] = action(plans,reason:available ? "hades2.worldActions.noTarget" : "hades2.error.worldActionUnavailable",button:.init(lease == nil ? "host.control.apply" : "host.cancel"),latched:lease != nil)
        return c
    }
    private static func isBrowsable(group: String, mode: String, kind: String) -> Bool {
        if mode.isEmpty { return ["pickup","olympian","special"].contains(group) && (["loot","consumable"].contains(kind) || group == "pickup" && kind == "trait") }
        return group == "exact" && ["ordinaryNative","chaosBlessing","chaosCurse","seleneSpell","direct","costume","keepsake","storeTrait","standaloneEffect","weaponBase","weaponAspect","arcana","familiar","biomeState"].contains(mode)
    }
    static func isBrowsable(_ row: BackendFields) -> Bool {
        isBrowsable(group: text(row["group"]) ?? "pickup", mode: text(row["acquisitionMode"]) ?? "", kind: text(row["kind"]) ?? "loot")
    }
    static func browsableCatalog(_ rows: [[String:Any]]) -> [[String:Any]] {
        rows.filter {
            isBrowsable(group: $0["group"] as? String ?? "pickup", mode: $0["acquisitionMode"] as? String ?? "", kind: $0["kind"] as? String ?? "loot")
        }
    }
    private static func catalog(_ state: BackendFields, ready: Bool) -> [String:Control] {
        func ordered(_ input:[BackendFields]) -> [BackendFields] { input.sorted { l,r in for key in ["sortSection","sortGroup","sortOrder"] { let a=l[key]?.number ?? .infinity,b=r[key]?.number ?? .infinity; if a != b { return a<b } }; return (text(l["id"]) ?? "") < (text(r["id"]) ?? "") } }
        let browseOnly = state["workbenchCatalogBrowsableOnly"] == .bool(true)
        // Exact rewards use a separate directory. A native picker exposed by
        // one of those rewards still belongs in the special-reward menu.
        let raw = ordered(rows(state["rewards"] ?? state["boons"]).filter {
            $0["group"] != .string("exact") || $0["nativeChoice"] == .bool(true)
        })
        let cap = fields(state["capabilities"]), generation = browseOnly ? nil : text(state["catalogGeneration"])
        let staticSources = Set(raw.filter{isBrowsable($0) && $0["nativeChoice"] == .bool(true)}.compactMap{text($0["sourceId"])})
        var special = raw.filter{$0["group"] == .string("special")}, seen=Set<String>(), c:[String:Control]=[:]
        for item in raw where item["nativeChoice"] == .bool(true) { guard let source=text(item["sourceId"]),seen.insert(source).inserted else {continue}; var row=item;row["id"] = .string("native-choice:"+source);row["kind"] = .string("native_choice");row["name"] = item["nativeChoiceTitle"] ?? item["sectionTitle"];row["englishName"] = item["nativeChoiceEnglishTitle"] ?? item["englishSectionTitle"];row["officialDescription"] = nil;row["sortOrder"] = .integer(.min);special.append(row) }
        for (rowID,inputID,items) in [("spawnOlympian","olympianReward",raw.filter{$0["group"] == .string("olympian")}), ("spawnPickup","pickupReward",raw.filter{$0["group"] == .string("pickup")}), ("spawnSpecial","specialReward",ordered(special))] {
            var options:[Choice]=[], targets:BackendFields=[:]
            for row in items {guard let id=text(row["id"]) else{continue};let modal=row["kind"] == .string("native_choice"), admitted=ready && generation != nil && cap[modal ? "specialChoice" : "spawnReward"] == .bool(true)
                var choice=Choice(id:id,names:names{lang in text(row[lang == "en" ? "englishName":"name"]) ?? text(row[lang == "en" ? "name":"englishName"]) ?? localized("hades2.spawn.rewardChoice",lang)},enabled:!ready || browseOnly || admitted,help:description(row));choice.button = .init(modal ? "host.control.open":"host.control.generate");choice.repeatable = admitted && !modal
                choice.browsable = (modal ? text(row["sourceId"]).map(staticSources.contains) == true : isBrowsable(row)) ? true : nil
                options.append(choice)
                if admitted { targets[id] = native(modal ? "open_special_choice":"spawn_reward",params:modal ? ["source":row["sourceId"]!] : ["reward":.string(id)],generation:generation,prior:state["catalogRevision"]) }
            };c[inputID] = .init(choices:options,selected:options.first(where:{$0.enabled != false}).map{.string($0.id)}); c[rowID]=action(targets,reason:options.isEmpty ? "hades2.spawn.noItems":"host.workbench.unavailable")
        }
        c["openSellTraits"] = .init(issue:ready && cap["sellTraits"] == .bool(true) ? nil : .init("hades2.error.sellNeedsTraitOwner"),binding:ready && cap["sellTraits"] == .bool(true) ? generation.map{["expectedGeneration":.string($0)]}:nil)
        return c
    }
    /// All current-run edits share one selected *physical* instance. Each
    /// operation retains its own current native evidence and typed input.
    private static func traits(_ state: BackendFields, ready: Bool) -> [String:Control] {
        typealias Variant = WorkbenchState.InputVariant
        typealias Presentation = WorkbenchState.SubjectAction
        let enabled = ready && fields(state["capabilities"])["traitMutation"] == .bool(true)
        let generation = text(state["catalogGeneration"])
        let source = ready ? rows(state["currentRunTraits"]) : []
        var controls: [String:Control] = [:], subjects: [Choice] = []
        var traitOwner: BackendFields?, mixedOwners = false
        var levels: [String:Variant] = [:], rarities: [String:Variant] = [:], uses: [String:Variant] = [:]
        var evidence: [String:BackendFields] = [:], presentations: [String:[String:Presentation]] = [:]

        func limitation(_ code: BackendValue?) -> Text {
            let key = "hades2.traits.limitation." + (text(code) ?? "default")
            return .init(BackendFiles.localizedTextIfPresent(key, "en") == nil ? "hades2.traits.limitation.default" : key)
        }
        for row in source {
            guard let g = text(row["generationId"]), let r = text(row["runId"]),
                  let instance = text(row["instanceId"]), let name = text(row["name"]),
                  let family = text(row["family"]), let level = row["level"]?.number.flatMap(Int64.init(exactly:)),
                  let count = row["sameNameCount"]?.number.flatMap(Int64.init(exactly:)),
                  case .string(let rarity) = row["rarity"] else { continue }
            let id = "\(g.utf8.count):" + g + "\(r.utf8.count):" + r + instance
            if enabled, let generation, !generation.isEmpty, !g.isEmpty, !r.isEmpty {
                // Match the native receipt's observed generation and actual run.
                // The selected instance must independently remain in its choices.
                var owner: BackendFields = ["generation": .string(generation), "traitGeneration": .string(g), "run": .string(r)]
                if let hero = text(fields(fields(state["metricOwnerScope"])["hero"])["token"]) { owner["hero"] = .string(hero) }
                if let prior = traitOwner, !WorkbenchState.Control.sameBinding(prior, owner) { mixedOwners = true }
                else { traitOwner = owner }
            } else { mixedOwners = true }
            let labels = names { language in
                text(row[language == "en" ? "englishName":"displayName"]) ??
                text(row[language == "en" ? "displayName":"englishName"]) ??
                localized("hades2.worker.catalogLocalization.unnamed.effect", language)
            }
            var detail = [Text("hades2.traits.level", arguments:[String(level)])]
            if BackendFiles.localizedTextIfPresent("hades2.rarity." + rarity, "en") != nil {
                detail.append(.init("hades2.rarity." + rarity))
            }
            if count > 1 { detail.append(.init("hades2.traits.instances",arguments:[String(count)])) }
            let group = fields(row["sourceGroup"])
            let systems = ["arcana","keepsake","familiar","weaponAspect","biomeState","temporary","hammer","hex","hexTalent","chaos"]
            let headers = names { language in
                if let label = text(group[language == "en" ? "englishTitle":"title"]) { return label }
                if systems.contains(family), let label = BackendFiles.localizedTextIfPresent("hades2.traits.family." + family, language) { return label }
                if text(row["sourceId"]) != nil, let en = text(row["sourceEnglishName"]), let zh = text(row["sourceName"]) { return language == "en" ? en : zh }
                return labels[language]!
            }
            let terms = ["name","linkedTrait","linkedDisplayName","linkedEnglishName","sourceName","sourceEnglishName"].compactMap { text(row[$0]) }
            subjects.append(.init(id:id,names:labels,detail:detail,help:description(row),sectionNames:headers,searchTerms:terms))

            var args:BackendFields = ["generationId":.string(g),"runId":.string(r),"instanceId":.string(instance),
                "trait":.string(name),"family":.string(family),"expectedLevel":.integer(level),
                "expectedSameNameCount":.integer(count),"expectedRarity":.string(rarity)]
            let remaining = Hades2PackWorkbench.number(row["remainingUses"])
            if let remaining { args["expectedRemainingUses"] = remaining }
            let canLevel = row["levelCapability"] == .string("increaseOne") && level < 999_999
            let canRarity = row["rarityCapability"] == .string("setExact")
            let canUses = row["canSetRemainingUses"] == .bool(true) && remaining != nil
            let canExpire = row["canExpire"] == .bool(true) && remaining != nil
            let canRemove = row["removalCapability"] == .string("singleInstanceForce")
            let canAdvance = row["canAdvanceLifecycle"] == .bool(true)
            levels[id] = .init(value:.integer(level), selected:.integer(canLevel ? level + 1 : level),
                minimum:canLevel ? .integer(level + 1) : nil, ceiling:.integer(999_999), inputEnabled:enabled && canLevel)
            let options: [String] = if case .array(let values) = row["availableRarities"] { values.compactMap(text) } else { [] }
            let available = options.isEmpty && !rarity.isEmpty ? [rarity] : options
            let selected: String? = if let index = available.firstIndex(of:rarity), available.indices.contains(index + 1) {
                available[index + 1]
            } else { available.contains(rarity) ? rarity : available.first }
            rarities[id] = .init(value:rarity.isEmpty ? nil:.string(rarity),selected:selected.map(BackendValue.string),
                choices:available.map { id in
                    let key = "hades2.rarity." + id
                    return BackendFiles.localizedTextIfPresent(key,"en") == nil ? .init(id:id,names:["en":id,"zh-CN":id]) : .init(id:id,title:.init(key))
                },inputEnabled:enabled && canRarity)
            let temporary = family == "temporary" && (remaining != nil || canUses || canExpire)
            uses[id] = temporary ? .init(value:remaining,inputEnabled:enabled && canUses) : .init(omitted:true)
            let prior = Dictionary(uniqueKeysWithValues:["lifecycleState","linkedTrait","removalScopeAllMatching","availableRarities"].map{($0,row[$0] ?? .null)})
            let admitted = [canLevel,canRarity && !options.isEmpty,canUses,canExpire,canRemove,canAdvance]
            for (index, command) in traitCommands.enumerated() {
                if enabled && admitted[index] {
                    evidence[command,default:[:]][id] = native(command,params:args,generation:generation,prior:.object(prior))
                }
            }
            presentations["set_trait_level",default:[:]][id] = .init(issue:canLevel ? nil:limitation(row["levelReason"]))
            presentations["set_trait_rarity",default:[:]][id] = .init(issue:canRarity ? nil:limitation(row["rarityReason"]))
            presentations["set_trait_remaining_uses",default:[:]][id] = .init(hidden:!temporary)
            presentations["expire_trait",default:[:]][id] = .init(hidden:!temporary)
            presentations["advance_trait_lifecycle",default:[:]][id] = .init(hidden:!canAdvance)
            var removal = Presentation(issue:canRemove ? nil:limitation(row["removalReason"]))
            if row["lifecycleState"] == .string("curse") { removal.button = .init("hades2.traits.chaos.cancelPair") }
            else if family == "temporary" { removal.button = .init("hades2.traits.temporary.cancel") }
            else if row["removalScopeAllMatching"] == .bool(true) {
                removal.buttonNames = names { language in
                    BackendFiles.localizedText("hades2.traits.removeAllMatching",language,[labels[language]!])
                }
            }
            presentations["remove_trait",default:[:]][id] = removal
        }
        controls["currentRunTrait"] = .init(choices:subjects,selected:subjects.first.map{.string($0.id)},
                                           selectionOwner:mixedOwners ? nil : traitOwner)
        controls["traitLevel"] = .init(variants:levels)
        controls["traitRarity"] = .init(variants:rarities)
        controls["traitUses"] = .init(variants:uses)
        for command in traitCommands {
            let targets = evidence[command] ?? [:]
            var control = action(targets,reason:"hades2.error.traitMutationNeedsOwner")
            control.allowedSubjects = targets.keys.sorted()
            control.subjectActions = presentations[command] ?? [:]
            controls[command] = control
        }
        return controls
    }
}
