import Foundation

/// The game's own names, descriptions and limits in English and Chinese, from
/// the installed 1.17.129 resources.
struct VampireSurvivorsCatalog: Decodable {
    struct Entry: Decodable {
        let en: String
        let zhCN: String
        let descEn: String?
        let descZh: String?
        let kind: String?
        let maxLevel: Int?
        let maxRank: Int?

        func name(for language: String) -> String {
            language == "zh-CN" ? (zhCN.isEmpty ? en : zhCN) : (en.isEmpty ? zhCN : en)
        }

        var names: [String: String] {
            ["en": en.isEmpty ? zhCN : en, "zh-CN": zhCN.isEmpty ? en : zhCN]
        }

        var help: [String: String]? {
            let e = (descEn ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let z = (descZh ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if e.isEmpty && z.isEmpty { return nil }
            return ["en": e.isEmpty ? z : e, "zh-CN": z.isEmpty ? e : z]
        }
    }

    let version: String
    let steamBuildID: String
    let weapons: [String: Entry]
    let characters: [String: Entry]
    let stages: [String: Entry]
    let powerups: [String: Entry]
    let arcanas: [String: Entry]
    let pickups: [String: Entry]
    let events: [String: Entry]
    let secrets: [String: Entry]

    static func load(nextTo manifestURL: URL) throws -> Self {
        let url = manifestURL.deletingLastPathComponent()
            .appendingPathComponent("vampire_survivors.game_catalog.json")
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }

    func powerUpMaxRank(_ id: String) -> Int { powerups[id]?.maxRank ?? 0 }

    /// The most levels any weapon or passive has.
    var highestLevel: Int { weapons.values.compactMap(\.maxLevel).max() ?? 1 }

    static let unlockCategories = ["characters", "stages", "weapons", "arcanas", "secrets", "collection"]

    func unlockable(_ category: String) -> [String: Entry]? {
        switch category {
        case "characters": characters
        case "stages": stages
        case "weapons": weapons
        case "collection": collection
        case "arcanas": arcanas
        case "secrets": secrets
        default: nil
        }
    }

    /// Everything the game's Collection can hold. A weapon and an item can share
    /// a name, so each ID starts with the game's own type for it. The game's
    /// DUMMY_ items are level-up offers, not things to find.
    private var collection: [String: Entry] {
        var found: [String: Entry] = [:]
        for (id, entry) in weapons { found["WeaponType." + id] = entry }
        for (id, entry) in pickups where !id.hasPrefix("DUMMY_") { found["ItemType." + id] = entry }
        return found
    }

    private func collectionChoice(_ id: String) -> WorkbenchState.Choice {
        let name = String(id.drop { $0 != "." }.dropFirst())
        if id.hasPrefix("WeaponType.") {
            let weapon = weaponChoice(name)
            return .init(id: id, names: weapon.names, help: weapon.help, section: weapon.section,
                         button: .init("vampireSurvivors.button.collectEntry"))
        }
        let section = "vampireSurvivors.section." + (name.contains("RELIC_") ? "relics" : "pickups")
        return .init(id: id, names: pickups[name]?.names, help: pickups[name]?.help, section: .init(section),
                     button: .init("vampireSurvivors.button.collectEntry"))
    }

    /// Every list the page shares between its pickers.
    var lists: [String: [WorkbenchState.Choice]] {
        func plain(_ entries: [String: Entry]) -> [WorkbenchState.Choice] {
            entries.keys.sorted().map { .init(id: $0, names: entries[$0]?.names, help: entries[$0]?.help) }
        }
        return [
            "equipment": weapons.keys.sorted().map(weaponChoice),
            "arcanas": arcanas.keys.sorted { (Int($0) ?? 0, $0) < (Int($1) ?? 0, $1) }.map(arcanaChoice),
            "characters": plain(characters), "stages": plain(stages), "secrets": plain(secrets),
            "powerUps": plain(powerups), "collection": collection.keys.sorted().map(collectionChoice),
            "pickups": Self.curatedPickupIDs.map(pickupChoice), "events": Self.curatedEventIDs.map(eventChoice),
        ]
    }

    func powerUpName(_ id: String, language: String) -> String {
        powerups[id]?.name(for: language) ?? id
    }

    func characterName(_ id: String, language: String) -> String {
        characters[id]?.name(for: language) ?? id
    }

    func weaponNames(_ id: String) -> [String: String] {
        weapons[id]?.names ?? ["en": id, "zh-CN": id]
    }

    func weaponChoice(_ id: String) -> WorkbenchState.Choice {
        let entry = weapons[id]
        let section: WorkbenchState.Text
        switch entry?.kind {
        case "passive": section = .init("vampireSurvivors.section.passives")
        case "evolution": section = .init("vampireSurvivors.section.evolutions")
        default: section = .init("vampireSurvivors.section.weapons")
        }
        return .init(id: id, names: entry?.names ?? ["en": id, "zh-CN": id],
                     help: entry?.help, section: section)
    }

    func arcanaChoice(_ id: String) -> WorkbenchState.Choice {
        let entry = arcanas[id]
        let sectionKey = "vampireSurvivors.section." + (entry?.kind == "darkana" ? "darkanas" : "arcanas")
        return .init(id: id, names: entry?.names ?? ["en": id, "zh-CN": id],
                     help: entry?.help, section: .init(sectionKey))
    }

    func pickupChoice(_ id: String) -> WorkbenchState.Choice {
        let entry = pickups[id]
        let sectionKey: String
        switch id {
        case "ROAST", "TP_WALL_CHICKEN", "COINBAG2", "COINBAGMAX":
            sectionKey = "vampireSurvivors.pickupSection.healingGold"
        case "VACUUM", "ROSARY", "OROLOGION", "TP_NEUTRON_BOMB":
            sectionKey = "vampireSurvivors.pickupSection.utility"
        default:
            sectionKey = "vampireSurvivors.pickupSection.buffs"
        }
        return .init(id: id, names: entry?.names ?? ["en": id, "zh-CN": id],
                     help: entry?.help, section: .init(sectionKey))
    }

    func eventChoice(_ id: String) -> WorkbenchState.Choice {
        let entry = events[id]
        return .init(id: id, names: entry?.names ?? ["en": id, "zh-CN": id])
    }

    /// `MakePickup` makes each of these. For single coins, small coin bags and
    /// gems it only logs that another method makes them.
    static let curatedPickupIDs: [String] = [
        "ROAST", "TP_WALL_CHICKEN", "COINBAG2", "COINBAGMAX",
        "VACUUM", "ROSARY", "OROLOGION", "TP_NEUTRON_BOMB",
        "CLOVER", "GILDED", "NFT", "GOLDFINGER", "SORBETTO", "RELIC_GOLDENEGG",
    ]

    static let curatedEventIDs: [String] = [
        "CANDYBOX", "GOLD_FEVER", "FREE_PASSIVE", "CHICKEN_BONANZA",
        "ROSARY", "LUCK_BOOST", "FIREBREATHING", "PET",
        "LIGHT_SOURCES", "PANIC_TIME", "CRAB_FEST", "ULTRA_WAVE",
        "SUMMON_MOLISE", "SUMMON_NIGHT",
    ]
}
