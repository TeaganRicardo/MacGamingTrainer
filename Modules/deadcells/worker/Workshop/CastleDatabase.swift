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
                guard let group = row["group"] as? Int, let value = values[group],
                      [0, 1, 2, 3].contains(value.doubleValue) else { continue }
            }
            if rule.name == "normalScrolls" || rule.name == "dualScrolls" {
                let triple = (row["tripleUps"] as? Int).flatMap(values.comparedToZero) ?? .orderedSame
                let dual = (row["doubleUps"] as? Int).flatMap(values.comparedToZero) ?? .orderedSame
                guard (triple == .orderedSame ? dual : triple) == .orderedDescending else { continue }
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
        for sample in rule.samples where sample != rule.initial {
            do {
                if try edits(rule, value: sample).count > 0 { return true }
            } catch is WorkshopRule.OutOfRange {
                continue // Only this candidate is unavailable; invalid structure still fails the read.
            }
        }
        return false
    }

    mutating func apply(_ rule: WorkshopRule, change: Any) throws -> Int {
        let value = try rule.validate(change)
        guard value != rule.initial else { return 0 }
        let plan = try edits(rule, value: value)
        guard plan.count > 0 else {
            throw WorkshopError("Workshop rule \(rule.name) changes no values in this game database.")
        }
        for (index, result) in plan.replacements { values.replace(index, with: result) }
        return plan.count
    }

    // A rule is offered only if one complete edit can be exported.
    private func edits(_ rule: WorkshopRule, value: NSNumber) throws -> (count: Int, replacements: [(Int, NSNumber)]) {
        var replacements = [(Int, NSNumber)]()
        var count = 0
        for target in placements(rule) {
            var edited = false
            for index in try leaves(target) {
                let result: NSNumber
                if let original = values[index] {
                    result = try rule.modify(original, value)
                    if result == original { continue }
                } else if rule.operation == .clear, target is Int || values.comparedToZero(index) != nil {
                    // Only a scalar field can be cleared from null. Arrays still require numeric leaves.
                    result = 0
                } else if let sign = values.comparedToZero(index) {
                    if sign == .orderedAscending, [.scale, .chance, .discount].contains(rule.operation) {
                        continue // These operations leave negative sentinels untouched.
                    }
                    throw WorkshopRule.OutOfRange("Integer outside the supported range for Workshop rule \(rule.name).")
                } else {
                    throw WorkshopError("Workshop rule expected a numeric CastleDB value.")
                }
                edited = true
                replacements.append((index, result))
            }
            if edited { count += 1 }
        }
        return (count, replacements)
    }

    func encoded() -> Data {
        var result = values.encoded()
        if result.last != 10 { result.append(10) }
        return result
    }
}
