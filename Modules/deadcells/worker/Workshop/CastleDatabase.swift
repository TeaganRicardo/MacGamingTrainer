import Foundation

struct CastleDatabase {
    typealias Object = [String: Any]
    private let sheets: [String: [Object]]
    private var values: DeadCellsJSON

    init(_ data: Data) throws {
        do { values = try DeadCellsJSON(data, requireUniqueFields: false) }
        catch { throw WorkshopError("Invalid Dead Cells CastleDB JSON.") }
        sheets = try Self.sheets(in: values.root)
    }

    static func readSheets(_ data: Data) throws -> [String: [Object]] {
        let root: Any
        do { root = try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) }
        catch { throw WorkshopError("Invalid Dead Cells CastleDB JSON.") }
        return try sheets(in: root)
    }

    private static func sheets(in root: Any) throws -> [String: [Object]] {
        guard let document = root as? Object else { throw WorkshopError("Dead Cells CastleDB must be an object.") }
        guard let tables = document["sheets"] as? [Any] else { throw WorkshopError("Dead Cells CastleDB has no sheets.") }
        var sheets = [String: [Object]]()
        for table in tables {
            guard let sheet = table as? Object, let name = sheet["name"] as? String,
                  let rows = sheet["lines"] as? [Object] else { throw WorkshopError("Invalid Dead Cells CastleDB sheet.") }
            guard sheets[name] == nil else { throw WorkshopError("Duplicate CastleDB sheet \(name).") }
            sheets[name] = rows
        }
        return sheets
    }

    private func targets(_ row: Any, _ path: ArraySlice<String>) -> [Any] {
        guard let field = path.first else { return [row] }
        if let rows = row as? [Any] { return rows.flatMap { targets($0, path) } }
        guard let next = (row as? Object)?[field] else { return [] }
        return targets(next, path.dropFirst())
    }

    private func placements(_ rule: WorkshopRule) -> [Any] {
        var result = [Any]()
        for row in sheets[rule.sheet] ?? [] {
            if let choices = rule.heroSkills {
                for case let skill as Object in row["skills"] as? [Any] ?? [] {
                    if let name = skill["skill"] as? String, choices.contains(name) {
                        result += targets(skill, rule.path.dropFirst())
                    }
                }
                continue
            }
            if rule.name == "skillCooldown" {
                guard let group = row["group"] as? Int, [0, 1, 2, 3].contains(values[group].doubleValue) else { continue }
            }
            if rule.name == "normalScrolls" || rule.name == "dualScrolls" {
                let triple = (row["tripleUps"] as? Int).map { values[$0].doubleValue } ?? 0
                let dual = (row["doubleUps"] as? Int).map { values[$0].doubleValue } ?? 0
                guard (triple == 0 ? dual : triple) > 0 else { continue }
            }
            result += targets(row, rule.path[...])
            if let other = rule.additionalPath { result += targets(row, other[...]) }
        }
        return result
    }

    private func leaves(_ field: Any) throws -> [Int] {
        if let list = field as? [Any] { return try list.flatMap(leaves) }
        guard let leaf = field as? Int else { throw WorkshopError("Workshop rule expected a numeric CastleDB value.") }
        return [leaf]
    }

    func hasEffect(_ rule: WorkshopRule) throws -> Bool {
        for target in placements(rule) {
            for sample in rule.samples {
                for index in try leaves(target) where try rule.modify(values[index], sample) != values[index] {
                    return true
                }
            }
        }
        return false
    }

    mutating func apply(_ rule: WorkshopRule, change: Any) throws -> Int {
        let value = try rule.validate(change)
        guard value != rule.initial else { return 0 }
        var count = 0
        for target in placements(rule) {
            var edited = false
            for index in try leaves(target) {
                let result = try rule.modify(values[index], value)
                if result != values[index] {
                    edited = true
                    values[index] = result
                }
            }
            if edited { count += 1 }
        }
        guard count > 0 else {
            throw WorkshopError("Workshop rule \(rule.name) changes no values in this game database.")
        }
        return count
    }

    func encoded() -> Data {
        var result = values.encoded()
        if result.last != 10 { result.append(10) }
        return result
    }
}
