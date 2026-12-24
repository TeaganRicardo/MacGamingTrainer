import Foundation

extension HadesLuaValue {
    static func typedScalar(_ value: Any?) throws -> Self {
        let invalid = SaveFailure("save_editor_invalid", "hades.saveEditor.error.invalidTypedValue",
                                  "Expected a typed Lua scalar.")
        guard let typed = value as? SaveObject, let kind = typed["luaType"] as? String else { throw invalid }
        let plain = typed["encoding"] == nil || typed["encoding"] is NSNull
        switch kind {
        case "nil" where plain: return .none
        case "boolean" where plain:
            guard let flag = saveBool(typed["value"]) else { throw invalid }
            return .boolean(flag)
        case "number": return .number(bits: try typedNumber(value).bitPattern)
        case "string":
            guard let text = typed["value"] as? String else { throw invalid }
            if plain { return .string(Data(text.utf8)) }
            // Foundation can decode "====" as a NUL. Require complete quartets and
            // at most two trailing pads, but keep Python's tolerance of nonzero pad bits.
            let padding = text.hasSuffix("==") ? 2 : text.hasSuffix("=") ? 1 : 0
            guard typed["encoding"] as? String == "base64", text.utf8.count % 4 == 0,
                  text.utf8.dropLast(padding).allSatisfy({ byte in
                      switch byte {
                      case 65...90, 97...122, 48...57, 43, 47: return true
                      default: return false
                      }
                  }), let bytes = Data(base64Encoded: text) else { throw invalid }
            return .string(bytes)
        default: throw invalid
        }
    }
}

/// Relationship identity belongs to the physical occurrence (including duplicates), not the NPC name.
/// Only catalogue-backed records may enter the ordinary domain; unknown fields stay in Advanced.
extension HadesLuaBrowser {
    static let relationshipRoots = ["Gift", "NPCInteractions", "AssistUnlocks"]
    static let labels = [
        "MetaUpgrades": [BackendFiles.localizedText("hades.worker.saveRelationships.mirror.of.night.active.ranks", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.mirror.of.night.active.ranks", "en")],
        "MetaUpgradesUnlocked": [BackendFiles.localizedText("hades.worker.saveRelationships.mirror.of.night.unlocked.talents", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.mirror.of.night.unlocked.talents", "en")],
        "MetaUpgradesSelected": [BackendFiles.localizedText("hades.worker.saveRelationships.mirror.of.night.selected.talents", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.mirror.of.night.selected.talents", "en")],
        "MetaUpgradeState": [BackendFiles.localizedText("hades.worker.saveRelationships.mirror.of.night.stored.ranks", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.mirror.of.night.stored.ranks", "en")],
        "MetaUpgradeStagesUnlocked": [BackendFiles.localizedText("hades.worker.saveRelationships.mirror.of.night.unlocked.stages", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.mirror.of.night.unlocked.stages", "en")],
        "ActiveMutators": [BackendFiles.localizedText("hades.worker.saveRelationships.active.challenge.conditions", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.active.challenge.conditions", "en")],
        "Resources": [BackendFiles.localizedText("hades.worker.saveRelationships.resource.balances", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.resource.balances", "en")],
        "LifetimeResourcesGained": [BackendFiles.localizedText("hades.worker.saveRelationships.lifetime.resource.gains", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.lifetime.resource.gains", "en")],
        "LifetimeResourcesSpent": [BackendFiles.localizedText("hades.worker.saveRelationships.lifetime.resource.spending", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.lifetime.resource.spending", "en")],
        "CurrentRun": [BackendFiles.localizedText("hades.worker.saveRelationships.current.run", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.current.run", "en")],
        "RunHistory": [BackendFiles.localizedText("hades.worker.saveRelationships.run.history", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.run.history", "en")],
        "Hero": [BackendFiles.localizedText("hades.worker.saveRelationships.zagreus", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.zagreus", "en")],
        "WeaponsUnlocked": [BackendFiles.localizedText("hades.worker.saveRelationships.unlocked.weapons", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.unlocked.weapons", "en")],
        "WeaponUnlocks": [BackendFiles.localizedText("hades.worker.saveRelationships.weapon.aspect.ranks", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.weapon.aspect.ranks", "en")],
        "LastWeaponUpgradeData": [BackendFiles.localizedText("hades.worker.saveAspects.selected.weapon.aspects", "zh-CN"), BackendFiles.localizedText("hades.worker.saveAspects.selected.weapon.aspects", "en")],
        "LastInteractedWeaponUpgrade": [BackendFiles.localizedText("hades.worker.saveAspects.last.selected.aspect", "zh-CN"), BackendFiles.localizedText("hades.worker.saveAspects.last.selected.aspect", "en")],
        "KeepsakeChambers": [BackendFiles.localizedText("hades.worker.saveRelationships.keepsake.encounter.counts", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.keepsake.encounter.counts", "en")],
        "LastAwardTrait": [BackendFiles.localizedText("hades.worker.saveRelationships.next.equip.keepsake", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.next.equip.keepsake", "en")],
        "LastAssistTrait": [BackendFiles.localizedText("hades.worker.saveRelationships.next.equip.companion", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.next.equip.companion", "en")],
        "Index": [BackendFiles.localizedText("hades.worker.saveAspects.aspect.index", "zh-CN"), BackendFiles.localizedText("hades.worker.saveAspects.aspect.index", "en")],
        "ItemIndex": [BackendFiles.localizedText("hades.worker.saveAspects.aspect.index", "zh-CN"), BackendFiles.localizedText("hades.worker.saveAspects.aspect.index", "en")],
        "WeaponName": [BackendFiles.localizedText("hades.worker.saveRelationships.weapon", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.weapon", "en")],
        "Weapons": [BackendFiles.localizedText("hades.worker.saveRelationships.equipped.weapons", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.equipped.weapons", "en")],
        "Traits": [BackendFiles.localizedText("hades.worker.saveRelationships.boons.and.effects", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.boons.and.effects", "en")],
        "MaxHealth": [BackendFiles.localizedText("hades.worker.saveRelationships.maximum.life", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.maximum.life", "en")],
        "Health": [BackendFiles.localizedText("hades.worker.saveRelationships.life", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.life", "en")],
        "Money": [BackendFiles.localizedText("hades.worker.saveRelationships.charon.s.obol", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.charon.s.obol", "en")],
        "NumRerolls": [BackendFiles.localizedText("hades.worker.saveRelationships.rerolls", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.rerolls", "en")],
        "Name": [BackendFiles.localizedText("hades.worker.saveRelationships.name", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.name", "en")],
        "Rarity": [BackendFiles.localizedText("hades.worker.saveRelationships.rarity", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.rarity", "en")],
        "Cleared": [BackendFiles.localizedText("hades.worker.saveRelationships.escaped", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.escaped", "en")],
        "TimesCleared": [BackendFiles.localizedText("hades.worker.saveRelationships.escape.count", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.escape.count", "en")],
        "TimesClearedWeapon": [BackendFiles.localizedText("hades.worker.saveRelationships.escapes.by.weapon", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.escapes.by.weapon", "en")],
        "WeaponRecordsClearTime": [BackendFiles.localizedText("hades.worker.saveRelationships.fastest.escapes.by.weapon", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.fastest.escapes.by.weapon", "en")],
        "WeaponRecordsShrinePoints": [BackendFiles.localizedText("hades.worker.saveRelationships.highest.heat.by.weapon", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.highest.heat.by.weapon", "en")],
        "ConsecutiveClears": [BackendFiles.localizedText("hades.worker.saveRelationships.consecutive.escapes", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.consecutive.escapes", "en")],
        "ConsecutiveClearsRecord": [BackendFiles.localizedText("hades.worker.saveRelationships.consecutive.escape.record", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.consecutive.escape.record", "en")],
        "CompletedRunsCache": [BackendFiles.localizedText("hades.worker.saveRelationships.completed.run.count.cache", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.completed.run.count.cache", "en")],
        "AccumulatedMetaPointsCache": [BackendFiles.localizedText("hades.worker.saveRelationships.accumulated.darkness.cache", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.accumulated.darkness.cache", "en")],
        "SpentShrinePointsCache": [BackendFiles.localizedText("hades.worker.saveRelationships.spent.heat.cache", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.spent.heat.cache", "en")],
        "GameplayTime": [BackendFiles.localizedText("hades.worker.saveRelationships.current.run.time.seconds", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.current.run.time.seconds", "en")],
        "TotalRequiredEnemyKills": [BackendFiles.localizedText("hades.worker.saveRelationships.required.enemy.kills", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.required.enemy.kills", "en")],
        "RecordClearedShrineThreshold": [BackendFiles.localizedText("hades.worker.saveRelationships.heat.records.by.weapon.and.boss.chamber", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.heat.records.by.weapon.and.boss.chamber", "en")],
        "RecordLastClearedShrineReward": [BackendFiles.localizedText("hades.worker.saveRelationships.heat.reward.records.by.weapon.and.boss.chamber", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.heat.reward.records.by.weapon.and.boss.chamber", "en")],
        "ClearedWithMetaUpgrades": [BackendFiles.localizedText("hades.worker.saveRelationships.mirror.rank.records.on.escape", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.mirror.rank.records.on.escape", "en")],
        "EncountersOccurredCache": [BackendFiles.localizedText("hades.worker.saveRelationships.encounter.occurrence.count.cache", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.encounter.occurrence.count.cache", "en")],
        "EncountersCompletedCache": [BackendFiles.localizedText("hades.worker.saveRelationships.encounter.completion.count.cache", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.encounter.completion.count.cache", "en")],
        "EndingRoomName": [BackendFiles.localizedText("hades.worker.saveRelationships.ending.chamber", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.ending.chamber", "en")],
        "EndingMoney": [BackendFiles.localizedText("hades.worker.saveRelationships.ending.obol", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.ending.obol", "en")],
        "WeaponsCache": [BackendFiles.localizedText("hades.worker.saveRelationships.recorded.weapons", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.recorded.weapons", "en")],
        "TraitCache": [BackendFiles.localizedText("hades.worker.saveRelationships.recorded.boons", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.recorded.boons", "en")],
        "MetaUpgradeCache": [BackendFiles.localizedText("hades.worker.saveRelationships.recorded.mirror.talents", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.recorded.mirror.talents", "en")],
        "RunDepthCache": [BackendFiles.localizedText("hades.worker.saveRelationships.run.depth.cache", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.run.depth.cache", "en")],
        "RoomCountCache": [BackendFiles.localizedText("hades.worker.saveRelationships.chamber.count.cache", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.chamber.count.cache", "en")],
        "BiomeDepthCache": [BackendFiles.localizedText("hades.worker.saveRelationships.biome.depth.cache", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.biome.depth.cache", "en")],
        "MetaPointsCache": [BackendFiles.localizedText("hades.worker.saveRelationships.recorded.darkness", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.recorded.darkness", "en")],
        "ShrinePointsCache": [BackendFiles.localizedText("hades.worker.saveRelationships.recorded.heat", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.recorded.heat", "en")],
        "EndingKeepsakeName": [BackendFiles.localizedText("hades.worker.saveRelationships.ending.keepsake", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.ending.keepsake", "en")],
        "EasyModeLevel": [BackendFiles.localizedText("hades.worker.saveRelationships.accumulated.god.mode.strength", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.accumulated.god.mode.strength", "en")],
        "TargetShrinePointThreshold": [BackendFiles.localizedText("hades.worker.saveRelationships.target.heat.threshold", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.target.heat.threshold", "en")],
        "SquelchedHermes": [BackendFiles.localizedText("hades.worker.saveRelationships.hermes.dialogue.silenced", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.hermes.dialogue.silenced", "en")],
        "RunClearMessage": [BackendFiles.localizedText("hades.worker.saveRelationships.escape.result.message", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.escape.result.message", "en")],
        "Level": [BackendFiles.localizedText("hades.worker.saveRelationships.rank", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.rank", "en")],
        "timestamp": [BackendFiles.localizedText("hades.worker.saveRelationships.save.timestamp", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.save.timestamp", "en")],
        "location": [BackendFiles.localizedText("hades.worker.saveRelationships.save.location", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.save.location", "en")],
        "easy_mode": [BackendFiles.localizedText("hades.worker.saveRelationships.god.mode.file.header", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.god.mode.file.header", "en")],
        "notable_lua_data": [BackendFiles.localizedText("hades.worker.saveRelationships.summary.labels.file.header", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.summary.labels.file.header", "en")],
        "map_name": [BackendFiles.localizedText("hades.worker.saveRelationships.current.map.file.header", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.current.map.file.header", "en")],
        "next_map_name": [BackendFiles.localizedText("hades.worker.saveRelationships.next.map.file.header", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.next.map.file.header", "en")],
        "completed_runs": [BackendFiles.localizedText("hades.worker.saveRelationships.run.count.file.header", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.run.count.file.header", "en")],
        "accumulated_meta_points": [BackendFiles.localizedText("hades.worker.saveRelationships.accumulated.darkness.file.header", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.accumulated.darkness.file.header", "en")],
        "active_shrine_points": [BackendFiles.localizedText("hades.worker.saveRelationships.heat.file.header", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.heat.file.header", "en")],
        "hard_mode": [BackendFiles.localizedText("hades.worker.saveRelationships.hell.mode.file.header", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.hell.mode.file.header", "en")],
        "TextLinesRecord": [BackendFiles.localizedText("hades.worker.saveRelationships.recorded.scenes", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.recorded.scenes", "en")],
        "CodexStatus": [BackendFiles.localizedText("hades.worker.saveRelationships.codex.records", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.codex.records", "en")],
        "SelectedChapterName": [BackendFiles.localizedText("hades.worker.saveRelationships.selected.codex.chapter", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.selected.codex.chapter", "en")],
        "SelectedEntryNames": [BackendFiles.localizedText("hades.worker.saveRelationships.selected.codex.entries.by.chapter", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.selected.codex.entries.by.chapter", "en")],
        "Amount": [BackendFiles.localizedText("hades.worker.saveRelationships.codex.accumulated.progress", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.codex.accumulated.progress", "en")],
        "Unlocked": [BackendFiles.localizedText("hades.worker.saveProgress.unlocked", "zh-CN"), BackendFiles.localizedText("hades.worker.saveProgress.unlocked", "en")],
        "Flags": [BackendFiles.localizedText("hades.worker.saveRelationships.story.flags", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.story.flags", "en")],
        "HardMode": [BackendFiles.localizedText("hades.worker.saveRelationships.hell.mode", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.hell.mode", "en")],
        "FistUnlocked": [BackendFiles.localizedText("hades.worker.saveRelationships.twin.fists.unlock.story.flag", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.twin.fists.unlock.story.flag", "en")],
        "GunUnlocked": [BackendFiles.localizedText("hades.worker.saveRelationships.adamant.rail.unlock.story.flag", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.adamant.rail.unlock.story.flag", "en")],
        "AspectsUnlocked": [BackendFiles.localizedText("hades.worker.saveRelationships.aspect.unlock.story.flag", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.aspect.unlock.story.flag", "en")],
        "QuestStatus": [BackendFiles.localizedText("hades.worker.savePlan.prophecy.progress", "zh-CN"), BackendFiles.localizedText("hades.worker.savePlan.prophecy.progress", "en")],
        "Cosmetics": [BackendFiles.localizedText("hades.worker.saveRelationships.house.renovations", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.house.renovations", "en")],
        "CosmeticsAdded": [BackendFiles.localizedText("hades.worker.saveRelationships.purchased.renovations", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.purchased.renovations", "en")],
        "GameState": [BackendFiles.localizedText("hades.worker.saveRelationships.persistent.progress", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.persistent.progress", "en")],
        "Gift": [BackendFiles.localizedText("hades.worker.saveRelationships.relationships.and.gifts", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.relationships.and.gifts", "en")],
        "Value": [BackendFiles.localizedText("hades.worker.saveRelationships.gift.progress", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.gift.progress", "en")],
        "NewTraits": [BackendFiles.localizedText("hades.worker.saveRelationships.newly.granted.traits.label", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.newly.granted.traits.label", "en")],
        "NPCInteractions": [BackendFiles.localizedText("hades.worker.saveRelationships.character.interaction.counts", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.character.interaction.counts", "en")],
        "AssistUnlocks": [BackendFiles.localizedText("hades.worker.saveRelationships.companion.unlocks", "zh-CN"), BackendFiles.localizedText("hades.worker.saveRelationships.companion.unlocks", "en")],
    ]

    func label(_ key: HadesLuaValue, _ locale: String, _ catalog: HadesSaveCatalog) -> String {
        if case .string(let raw) = key, let name = codec.catalog.resourceNames[raw]?[locale] { return name }
        let name = key.display
        // All known IDs are ASCII. Swift would otherwise display e.g.
        // FistKillTrait as FistKillTrait, despite different Lua bytes.
        guard name.utf8.allSatisfy({ $0 < 128 }) else { return name }
        return catalog.names[name]?[locale] ?? Self.labels[name]?[locale == "zh-CN" ? 0 : 1] ?? name
    }

    func relationship(_ item: HadesLuaValue, path: [String], keys: [HadesLuaValue], full: Bool) throws -> SaveObject? {
        guard (2...5).contains(keys.count), case .string(let state) = keys[0], state.elementsEqual("GameState".utf8),
              case .string(let ownerKey) = keys[1], let root = Self.relationshipRoots.first(where: { ownerKey.elementsEqual($0.utf8) })
        else { return nil }
        let catalog = try HadesSaveCatalog.shared.get()
        let ids = catalog.nativeIds
        if keys.count >= 3 {
            let options = root == "AssistUnlocks" ? ids.traits : ids.characters
            guard case .string(let raw) = keys[2], let name = String(data: raw, encoding: .utf8),
                  let known = options.firstIndex(of: name), options[known].utf8.elementsEqual(raw),
                  catalog.names[name] != nil, !ids.diagnostics.contains(name) else { return nil }
        }
        if keys.count >= 4 {
            guard root == "Gift", case .string(let field) = keys[3],
                  field == Data("NewTraits".utf8) || (keys.count == 4 && field == Data("Value".utf8)) else { return nil }
        }
        var name = label(keys.last!, language, catalog), english = label(keys.last!, "en", catalog)
        if keys.count == 5 {
            guard case .number(let bits) = keys[4] else { return nil }
            let index = Double(bitPattern: bits)
            guard index.isFinite, index >= 1, index.rounded() == index else { return nil }
            let suffix = String(format: " #%.0f", index)
            english = BackendFiles.localizedText("hades.worker.saveRelationships.newly.granted.trait", "en") + suffix
            name = language == "zh-CN" ? BackendFiles.localizedText("hades.worker.saveRelationships.newly.granted.trait", "zh-CN") + suffix : english
        }
        // All roots share GameState. Each character/companion owns its descendants;
        // indexed grants form one subgroup under that character's NewTraits table.
        let owner = keys.count >= 3 ? 2 : 0
        let group = keys.count == 5 ? 3 : (keys.count >= 3 ? 1 : 0)
        let groupID = keys.count == 5 ? path[4] : path[owner + 1]
        let table = item.kind == "table", editable = keys.count >= 3 && !table
        var row: SaveObject = [
            "id": path.last!, "baselineGeneration": generation, "name": name, "englishName": english,
            "group": label(keys[group], language, catalog), "groupId": groupID,
            "owner": label(keys[owner], language, catalog), "ownerId": path[owner + 1],
            "valueType": item.kind, "displayValue": item.display, "hasChildren": table, "editable": editable,
            "operations": editable ? ["set"] : [], "warning": Self.physicalWarning(language),
        ]
        if full || !table { row["typedValue"] = item.typed }
        return row
    }

    /// A stored row belongs to its immediate table unless the editor treats
    /// an ancestor (e.g. one numbered run) as the whole paging unit.
    func storedRow(_ item: HadesLuaValue, path: [String], keys: [HadesLuaValue], full: Bool,
                   catalog: HadesSaveCatalog, entity: Int?) -> SaveObject {
        let depth = keys.count
        let zh = language == "zh-CN"
        let titles = keys.map { label($0, language, catalog) }
        let table = item.kind == "table"
        var row: SaveObject = [
            "id": path.last!, "baselineGeneration": generation, "name": titles.last!,
            "englishName": label(keys.last!, "en", catalog), "groupId": path[depth - 1],
            "group": titles.dropLast().last ?? (BackendFiles.localizedText("hades.worker.saveAdvanced.global.state", zh ? "zh-CN" : "en")),
            "owner": titles.dropLast().joined(separator: " › "), "ownerId": path[depth - 1],
            "valueType": item.kind, "displayValue": item.display, "hasChildren": table, "editable": !table,
            "operations": table ? [] : ["set"], "warning": Self.physicalWarning(language),
        ]
        if let entity, depth >= entity {
            let rootDepth = keys[0].display == "GameState" ? 2 : 1
            row["owner"] = titles[entity - 1]
            row["ownerId"] = path[entity]
            if depth <= entity + 1 {
                row["group"] = titles[rootDepth - 1]
                row["groupId"] = path[entity]
            }
        }
        if full || !table { row["typedValue"] = item.typed }
        return row
    }

    func ordinaryRow(_ item: HadesLuaValue, path: [String], keys: [HadesLuaValue], full: Bool) throws -> SaveObject? {
        try relationship(item, path: path, keys: keys, full: full)
            ?? resourceRecord(item, path: path, keys: keys, full: full)
            ?? progression(item, path: path, keys: keys, full: full)
            ?? equipment(item, path: path, keys: keys, full: full)
            ?? narrative(item, path: path, keys: keys, full: full)
            ?? runRecord(item, path: path, keys: keys, full: full)
    }

    func matchesSearch(_ row: SaveObject, keys: [HadesLuaValue], words: [Substring],
                       catalog: HadesSaveCatalog, known: Bool = true) throws -> Bool {
        if words.isEmpty { return true }
        var terms = ["name", "englishName", "owner", "group", "displayValue"].compactMap { row[$0] as? String }
        for key in keys { terms += [label(key, "en", catalog), label(key, "zh-CN", catalog)] }
        // Add purpose-specific terms only for recognized records, never
        // for a raw occurrence with a similarly named or invalid field.
        if known {
            let root = keys.first?.display == "GameState" ? keys.dropFirst().first?.display : keys.first?.display
            switch root {
            case "TextLinesRecord" where row["content"] != nil, "CodexStatus": try appendNarrativeText(&terms, keys: keys)
            case "MetaUpgradesSelected":
                if keys.count == 3, case .number(let bits) = keys[2] {
                    terms.append(Self.mirrorSlot(Int(Double(bitPattern: bits))).zh)
                }
            case "Gift":
                if keys.count == 5 { terms.append(BackendFiles.localizedText("hades.worker.saveRelationships.newly.granted.traits", "zh-CN") + keys.last!.display) }
            case "RunHistory", "CurrentRun", "RecordLastClearedShrineReward":
                if let labels = Self.runIndexNames(keys) { terms.append(labels.zh) }
            default: break
            }
        }
        let text = HadesCatalog.folded(terms.joined(separator: " "))
        return words.allSatisfy { text.range(of: $0, options: .literal) != nil }
    }

    func ownerPage(_ params: SaveObject, domain: String) throws -> SaveObject {
        let invalid = SaveFailure("save_editor_invalid", "hades.saveEditor.error.invalidQuery",
                                  "Invalid query, owner or page.")
        guard let offset = BackendFiles.integer(params["offset"] ?? 0), offset >= 0,
              let limit = BackendFiles.integer(params["limit"] ?? 100), (1...200).contains(limit),
              let query = (params["query"] ?? "") as? String, query.unicodeScalars.count <= 256 else { throw invalid }
        let catalog = try HadesSaveCatalog.shared.get()
        let words = HadesCatalog.folded(query).split(whereSeparator: \.isWhitespace)
        var breadcrumbs = [[String: String]]()
        var groups = [String: [SaveObject]](), order = [String](), matches = Set<String>()
        func append(_ row: SaveObject, keys: [HadesLuaValue]) throws {
            let owner = row["ownerId"] as! String
            if groups[owner] == nil { order.append(owner) }
            groups[owner, default: []].append(row)
            if !words.isEmpty, !matches.contains(owner), try matchesSearch(row, keys: keys, words: words, catalog: catalog) {
                matches.insert(owner)
            }
        }
        // A more specific root (Hero, GameplayTime) precedes CurrentRun and
        // already covers its deeper rows. Deduplicate the path, never the key.
        var visitedRoots = Set<String>()
        func visit(_ node: HadesLuaValue, _ path: [String], _ keys: [HadesLuaValue], depth: Int, include: Bool) throws {
            if domain == "all" && visitedRoots.contains(path.last!) { return }
            let fields: SaveObject?
            switch domain {
            case "all": fields = try ordinaryRow(node, path: path, keys: keys, full: false)
            case "equipment":
                if keys.count >= 2, keys[0].display == "CurrentRun", keys[1].display == "Hero" {
                    fields = try runRecord(node, path: path, keys: keys, full: false)
                } else {
                    fields = try equipment(node, path: path, keys: keys, full: false)
                }
            case "progression": fields = try progression(node, path: path, keys: keys, full: false)
            case "resources": fields = try resourceRecord(node, path: path, keys: keys, full: false)
            case "relationships": fields = try relationship(node, path: path, keys: keys, full: false)
            case "narrative": fields = try narrative(node, path: path, keys: keys, full: false)
            default: fields = try runRecord(node, path: path, keys: keys, full: false, domain: domain)
            }
            guard let row = fields else {
                if !include {
                    let ordinary = try domain == "all" ? nil : ordinaryRow(node, path: path, keys: keys, full: false)
                    if ordinary == nil {
                        throw SaveFailure("save_editor_invalid", "hades.saveEditor.error.requiresAdvanced",
                                          "This field has no ordinary purpose descriptor. Open its typed occurrence in Advanced.")
                    }
                    throw invalid
                }
                return
            }
            if include {
                // Top-level balances already have a semantic row when uniquely
                // addressable. A direct visit to the table shows every occurrence.
                if keys.count == 3, keys[1].display == "Resources",
                   groups["resource:" + keys[2].display] != nil { return }
                if keys.count == 3, keys[1].display == "QuestStatus",
                   groups["prophecy:" + keys[2].display]?.contains(where: {
                       $0["id"] as? String == "prophecyStatus:" + keys[2].display
                   }) == true { return }
                if keys.count == 3, keys[1].display == "AssistUnlocks",
                   groups["companionLevel:" + keys[2].display] != nil { return }
                try append(writable(row, keys: keys), keys: keys)
            }
            guard depth > 0 || !query.isEmpty, case .table(_, let entries) = node else { return }
            for (i, entry) in entries.enumerated() {
                try visit(entry.value, path + [path.last! + "/\(i * 2 + 1)"], keys + [entry.key], depth: depth - 1, include: true)
            }
        }
        if let parent = params["parentId"], !(parent is NSNull) {
            guard let id = parent as? String else { throw invalid }
            let (node, path, keys, tokens) = try resolve(id)
            guard Self.isGlobalValue(tokens), case .table = node else { throw invalid }
            breadcrumbs = zip(path, ["Lua"] + keys.map { label($0, language, catalog) }).map { ["id": $0, "name": $1] }
            try visit(node, path, keys, depth: 1, include: false)
        } else {
            func wants(_ section: String) -> Bool { domain == "all" || domain == section }
            func semantic(_ fields: SaveObject, keys: [HadesLuaValue]) throws {
                var row = fields
                row.removeValue(forKey: "domain")
                row["typedValue"] = row.removeValue(forKey: "value")
                row["baselineGeneration"] = generation
                try append(row, keys: keys)
            }
            // The semantic controls precede all stored occurrences, including
            // controls whose linked physical fields are also browsable.
            if wants("resources") {
                for row in try codec.balances(document, language: language) {
                    let key = (row["id"] as! String).dropFirst("resource:".count)
                    try semantic(row, keys: [.string(Data(key.utf8))])
                }
            }
            if wants("progression") {
                for pair in try HadesSaveMirror.read(document) {
                    try semantic(pair.row(language), keys: pair.keys)
                }
            }
            if wants("equipment") {
                for row in try HadesSaveAspects(file: document, catalog: codec.catalog).rows(language) {
                    let parts = (row["id"] as! String).split(separator: ":")
                    let weapon = String(parts[1])
                    var keys: [HadesLuaValue] = [.string(Data(weapon.utf8))]
                    if parts.count == 3 {
                        let trait = catalog.weapons[weapon]![Int(parts[2])! - 1].trait
                        keys.append(.string(Data(trait.utf8)))
                    }
                    try semantic(row, keys: keys)
                }
            }

            for field in HadesSaveProgress.fields(document, catalog: catalog, domain: domain,
                                                  includeMissing: domain == "equipment" || !words.isEmpty) {
                try semantic(field.row(catalog, language), keys: [.string(Data(field.key.utf8))])
            }

            // Index each root table once. Ambiguous roots have no unique
            // ordinary owner; duplicate entries below a root remain distinct.
            var indices = [String: [Data: Int]]()
            func unique(_ item: HadesLuaValue, at id: String, _ name: String) -> (String, HadesLuaValue)? {
                guard case .table(_, let entries) = item else { return nil }
                if indices[id] == nil {
                    var slots = [Data: Int](), seen = Set<Data>()
                    for (i, entry) in entries.enumerated() {
                        guard case .string(let key) = entry.key else { continue }
                        slots[key] = seen.insert(key).inserted ? i : nil
                    }
                    indices[id] = slots
                }
                guard let i = indices[id]?[Data(name.utf8)] else { return nil }
                return (id + "/\(i * 2 + 1)", entries[i].value)
            }
            let root = prefix + "0"
            func roots(_ keys: [String], under parent: String? = nil) throws {
                var owner = document.values[0], path = [root], ancestors = [HadesLuaValue]()
                if let parent {
                    guard let (id, table) = unique(owner, at: root, parent) else { return }
                    owner = table
                    path.append(id)
                    ancestors.append(.string(Data(parent.utf8)))
                }
                for key in keys {
                    guard let (id, node) = unique(owner, at: path.last!, key) else { continue }
                    try visit(node, path + [id], ancestors + [.string(Data(key.utf8))], depth: 2, include: true)
                    if domain == "all" { visitedRoots.insert(id) }
                }
            }
            if wants("narrative") {
                for reward in try HadesSaveReward.rows(document) {
                    try semantic(reward.row(catalog, resources: codec.catalog, language: language),
                                 keys: [.string(Data(reward.quest.utf8))])
                }
            }
            if wants("resources") { try roots(Self.resourceRoots, under: "GameState") }
            if wants("progression") { try roots(Self.progressionRoots, under: "GameState") }
            if wants("equipment") {
                try roots(Self.equipmentRoots, under: "GameState")
                try roots(["Hero"], under: "CurrentRun")
            }
            if wants("relationships") { try roots(Self.relationshipRoots, under: "GameState") }
            if wants("narrative") {
                try roots(["TextLinesRecord", "CodexStatus"])
                try roots(Self.narrativeRoots, under: "GameState")
            }
            if wants("statistics") {
                try roots(Self.statisticsRoots, under: "GameState")
                try roots(["GameplayTime"], under: "CurrentRun")
            }
            if wants("statistics") || wants("resources") {
                for record in try HadesSaveRecords.read(document, domain: domain) {
                    try semantic(record.row(language), keys: record.searchKeys)
                }
            }
            if wants("history") {
                try roots(["RunHistory"], under: "GameState")
                try roots(["CurrentRun"])
            }
        }
        var rows = [SaveObject](), total = 0, start = offset
        for owner in order where words.isEmpty || matches.contains(owner) {
            let group = groups[owner]!
            if total + group.count > offset && rows.count < limit {
                if rows.isEmpty { start = total }
                rows += group
            }
            total += group.count
        }
        return ["workspaceId": params["workspaceId"]!, "baselineGeneration": generation, "rows": rows, "total": total,
                "offset": start, "limit": rows.count, "nextOffset": start + rows.count,
                "parentId": params["parentId"] ?? NSNull(), "breadcrumbs": breadcrumbs]
    }
}
