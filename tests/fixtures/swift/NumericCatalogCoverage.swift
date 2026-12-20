import TrainerCore

/// The Host catalog is independent of the typed editor declarations and includes
/// counts, time, rates and native probability rows, not just relative fields.
enum NumericCatalogUnit: String {
    case count, amount, seconds, wholeSeconds, perSecond, nativeIntegerProbability
}

func numericCatalogIssues(
    _ module: String, _ catalog: TrainerCheatCatalog, percent: [String: TrainerPercentField],
    other: [String: NumericCatalogUnit]
) -> [String] {
    let actual = Set(catalog.definitions(ofKind: .value).map(\.id))
    let ratioIDs = Set(percent.keys)
    let otherIDs = Set(other.keys)
    let classified = ratioIDs.union(otherIDs)
    var issues: [String] = []
    for id in actual.subtracting(classified).sorted() {
        issues.append("\(module): \(id): numeric classification; expected exactly one, got none.")
    }
    for id in classified.subtracting(actual).sorted() {
        issues.append("\(module): \(id): Host numeric definition; expected value, got \(catalog.definition(id: id)?.kind.rawValue ?? "missing").")
    }
    for id in ratioIDs.intersection(otherIDs).sorted() {
        issues.append("\(module): \(id): numeric classification; expected exactly one, got percentage and \(other[id]!.rawValue).")
    }
    for id in ratioIDs.sorted() {
        guard let binding = percent[id]?.binding else { continue }
        if binding.valueID != id {
            issues.append("\(module): \(id): value binding; expected \(id), got \(binding.valueID).")
        }
        if let toggle = binding.toggleID, catalog.definition(id: toggle)?.kind != .toggle {
            issues.append("\(module): \(id): paired definition; expected toggle \(toggle), got \(catalog.definition(id: toggle)?.kind.rawValue ?? "missing").")
        }
    }
    return issues
}

func checkNumericCatalog(
    _ module: String, _ catalog: TrainerCheatCatalog, percent: [String: TrainerPercentField],
    other: [String: NumericCatalogUnit]
) {
    let issues = numericCatalogIssues(module, catalog, percent: percent, other: other)
    precondition(issues.isEmpty, issues.joined(separator: "\n"))
}
