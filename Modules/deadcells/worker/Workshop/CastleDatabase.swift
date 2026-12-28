import Foundation

struct CastleDatabase {
    typealias Object = [String: Any]
    private let sheets: [String: [Object]]
    private var values: LosslessJSONScalars

    init(_ data: Data) throws {
        do { values = try LosslessJSONScalars(data, requireUniqueFields: false) }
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

    struct AppliedRule {
        let count: Int
        let example: [String: String]?
    }

    mutating func apply(_ rule: WorkshopRule, change: Any, preview: Bool) throws -> AppliedRule {
        let value = try rule.validate(change)
        guard value != rule.initial else { return AppliedRule(count: 0, example: nil) }
        let plan = try edits(rule, value: value)
        guard plan.count > 0 else {
            throw WorkshopError("Workshop rule \(rule.name) changes no values in this game database.")
        }
        let sample = preview && rule.isPercent ? plan.replacements.first?.0 : nil
        let before = sample.flatMap(numericText)
        for (index, result) in plan.replacements {
            switch result {
            case .number(let value): values.replace(index, with: value)
            case .integer(let token): values.replace(index, withInteger: token)
            }
        }
        let example = before.flatMap { before in
            sample.flatMap(numericText).map { ["before": before, "after": $0] }
        }
        return AppliedRule(count: plan.count, example: example)
    }

    private func numericText(at index: Int) -> String? {
        values[index]?.stringValue ?? values.wideInteger(index)
    }

    // A rule is offered only if one complete edit can be exported.
    private func edits(_ rule: WorkshopRule, value: NSNumber) throws -> (count: Int, replacements: [(Int, WorkshopRule.Edit)]) {
        var replacements = [(Int, WorkshopRule.Edit)]()
        var count = 0
        for target in placements(rule) {
            var edited = false
            for index in try leaves(target) {
                guard let result = try rule.edit(values, at: index, change: value, scalar: target is Int) else { continue }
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
