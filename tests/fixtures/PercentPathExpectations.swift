import Foundation
import TrainerCore

enum PercentMatrixMismatch: Error {
    case inventory(String, [String])
    case encoding(String)
}

/// A numeric round trip alone cannot distinguish two fields with the same unit and range.
func checkWorkbenchMatrix(_ module: String, fields: [String: TrainerPercentField],
                          matrixPath: String = CommandLine.arguments[1]) throws {
    let matrix = try String(contentsOfFile: matrixPath, encoding: .utf8)
    let rows = matrix.split(separator: "\n").dropFirst().map { $0.components(separatedBy: "\t") }
    precondition(rows.allSatisfy { $0.count == 9 }, "invalid percentage matrix row")
    let moduleRows = rows.filter { $0[0] == module && $0[1] == "workbench" }
    let expected = Dictionary(uniqueKeysWithValues: moduleRows.map { ($0[2], $0) })
    let mismatches = Set(fields.keys).symmetricDifference(expected.keys).sorted()
    guard mismatches.isEmpty else { throw PercentMatrixMismatch.inventory(module, mismatches) }
    for (id, field) in fields {
        let row = expected[id]!
        let name = "\(module).\(id)"
        let lower = Int(row[6])!, upper = Int(row[7])!
        precondition(String(describing: field.meaning) == row[3], "\(name): meaning")
        guard String(describing: field.unit) == row[4] else { throw PercentMatrixMismatch.encoding(name) }
        precondition(field.basis == row[5], "\(name): basis")
        precondition(field.bounds == Decimal(lower)...Decimal(upper), "\(name): bounds")
        let step = row[8] == "-" ? nil : Decimal(Int(row[8])!)
        precondition(field.step == step, "\(name): displayed step")
        let sample = step == 100 ? 200 : (upper == 100 ? 50 : 150)
        for value in [lower, upper, 100, sample] {
            let encoded = try field.parse("\(value)%")
            let answer = row[4] == "factor" ? Double(value) / 100 : Double(value)
            precondition(encoded == answer, "\(name): encoding \(value)%")
            let reloaded = try field.parse(field.editable(encoded))
            precondition(reloaded == encoded, "\(name): readback")
        }
        for invalid in [lower - 1, upper + 1] {
            do { _ = try field.parse("\(invalid)%"); preconditionFailure("\(name): accepted \(invalid)%") }
            catch TrainerPercentField.InputError.outsideRange {}
        }
    }
}
