import Foundation

/// Derived, version-specific scalar rules, not game asset payloads. Absence
/// is not permission: a class, stat, humanity band or item without verified
/// data cannot expand writable Save scope.
struct LiesOfPSaveRules: Decodable {
    struct ClassProfile: Decodable {
        let baseLevel: Int
        let base: [String: Int]
    }
    struct HumanityBand: Decodable {
        let level, minimum: Int
    }

    static let firstStatKeys = ["ELFirstStat::E_VITALITY", "ELFirstStat::E_VIGOR",
                                "ELFirstStat::E_CAPACITY", "ELFirstStat::E_MOTIVITY",
                                "ELFirstStat::E_TECHNIQUE", "ELFirstStat::E_ADVANCE"]
    static let tenacity = "ELFirstStat::E_TENACITY"
    let schemaVersion: Int
    let steamBuildID: String
    let levelStart: Int
    let cumulative: [Int]
    let classes: [String: ClassProfile]
    let allowedTotals: [String: Set<Int>]
    let humanity: [HumanityBand]
    let humanityMax: Int
    let stackMaxima: [String: Int]
    let handlePairs: [String: String]
    let bladeMaxima: [String: Int]

    func nextCost(_ level: Int) -> Int? {
        guard level >= levelStart else { return nil }
        let index = level - levelStart
        guard cumulative.indices.contains(index) else { return nil }
        if index + 1 == cumulative.count { return 0 }
        let current = cumulative[index], next = cumulative[index + 1]
        guard current >= 0, next > current, Int32(exactly: next) != nil else { return nil }
        return next - current
    }

    /// The game stores invested points separately from class base. Reject
    /// unknown or inconsistent origins instead of repairing them. Hidden
    /// Tenacity remains part of the document, never an exposed allocation.
    func progressionBase(classCode: String?, level: Int?, nextLevel: Int?, stats: [String: Int]) -> ClassProfile? {
        guard let classCode, let origin = classes[classCode], let level, let nextLevel,
              Set(stats.keys) == Set(Self.firstStatKeys + [Self.tenacity]),
              stats[Self.tenacity] == 0,
              Self.firstStatKeys.allSatisfy({ key in
                  guard let base = origin.base[key], let amount = stats[key],
                        amount >= 0, amount <= Int32.max, base >= 0, base <= Int32.max else { return false }
                  return allowedTotals[key]?.contains(base + amount) == true
              }),
              level == origin.baseLevel + Self.firstStatKeys.reduce(0, { $0 + stats[$1]! }),
              nextCost(level) == nextLevel else { return nil }
        return origin
    }

    func investmentBounds(_ key: String, origin: ClassProfile) -> ClosedRange<Int>? {
        guard let base = origin.base[key], let allowed = allowedTotals[key], allowed.contains(base),
              let top = allowed.max(), top >= base,
              allowed.count >= top - base + 1,
              (base...top).allSatisfy(allowed.contains) else { return nil }
        return 0...(top - base)
    }

    func humanityLevel(_ value: Int) -> Int? {
        guard value >= 0, value <= humanityMax, let first = humanity.first, first.minimum == 0,
              let last = humanity.last, last.minimum <= humanityMax else { return nil }
        return humanity.last(where: { $0.minimum <= value })?.level
    }

    func humanityBounds(value: Int?, level: Int?) -> ClosedRange<Int>? {
        guard let value, let level, humanityLevel(value) == level,
              humanityMax > 0 else { return nil }
        return 0...humanityMax
    }

    func upgradeBounds(handle: String, blade: String, currentHandle: Int, currentBlade: Int) -> ClosedRange<Int>? {
        // Stock handles have no table. Only the proven original pair, a
        // zero handle grade, and known nonnegative blade grade can advance.
        guard handlePairs[handle] == blade, currentHandle == 0,
              let maximum = bladeMaxima[blade], currentBlade >= 0, currentBlade < maximum else { return nil }
        return currentBlade...maximum
    }
}
