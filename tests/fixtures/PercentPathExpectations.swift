import Foundation
import TrainerCore

enum PercentMatrixMismatch: Error {
    case inventory(String, [String])
    case encoding(String)
}

/// A numeric round trip alone cannot distinguish two fields with the same unit and range.
func checkWorkbenchMatrix(
    _ module: String, fields: [String: TrainerPercentField], matrixPath: String = CommandLine.arguments[1],
    validate: (Bool, String) -> Void = { condition, diagnostic in precondition(condition, diagnostic) }
) throws {
    let matrix = try String(contentsOfFile: matrixPath, encoding: .utf8)
    let rows = matrix.split(separator: "\n").dropFirst().map { $0.components(separatedBy: "\t") }
    guard rows.allSatisfy({ $0.count == 9 }) else {
        return validate(false, "invalid percentage matrix row")
    }
    let moduleRows = rows.filter { $0[0] == module && $0[1] == "workbench" }
    var expected = [String: [String]]()
    for row in moduleRows {
        guard expected.updateValue(row, forKey: row[2]) == nil else {
            return validate(false, "\(module).\(row[2]): duplicate percentage matrix field")
        }
    }
    let mismatches = Set(fields.keys).symmetricDifference(expected.keys).sorted()
    guard mismatches.isEmpty else { throw PercentMatrixMismatch.inventory(module, mismatches) }
    for (id, field) in fields {
        let name = "\(module).\(id)"
        guard let row = expected[id],
              let lower = Int(row[6]), let upper = Int(row[7]),
              lower <= upper, lower > Int.min, upper < Int.max else {
            return validate(false, "\(name): invalid matrix bounds")
        }
        validate(String(describing: field.meaning) == row[3], "\(name): meaning")
        guard String(describing: field.unit) == row[4] else { throw PercentMatrixMismatch.encoding(name) }
        validate(field.basis == row[5], "\(name): basis")
        validate(field.bounds == Decimal(lower)...Decimal(upper), "\(name): bounds")
        let step: Decimal?
        if row[8] == "-" {
            step = nil
        } else if let value = Int(row[8]) {
            step = Decimal(value)
        } else {
            return validate(false, "\(name): invalid matrix step")
        }
        validate(field.step == step, "\(name): displayed step")
        let sample = step == 100 ? 200 : (upper == 100 ? 50 : 150)
        for value in [lower, upper, 100, sample] {
            let encoded = try field.parse("\(value)%")
            let answer = row[4] == "factor" ? Double(value) / 100 : Double(value)
            validate(encoded == answer, "\(name): encoding \(value)%")
            let reloaded = try field.parse(field.editable(encoded))
            validate(reloaded == encoded, "\(name): readback")
        }
        for invalid in [lower - 1, upper + 1] {
            do { _ = try field.parse("\(invalid)%"); validate(false, "\(name): accepted \(invalid)%") }
            catch TrainerPercentField.InputError.outsideRange {}
        }
    }
}
