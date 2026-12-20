import Foundation
import TrainerCore

/// A numeric round trip alone cannot distinguish two fields with the same unit and range.
func checkWorkbenchMatrix(_ module: String, fields: [String: TrainerPercentField]) throws {
    let matrix = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
    let rows = matrix.split(separator: "\n").dropFirst().map { $0.components(separatedBy: "\t") }
        .filter { $0[0] == module && $0[1] == "workbench" }
    let expected = Dictionary(uniqueKeysWithValues: rows.map { ($0[2], $0) })
    precondition(Set(fields.keys) == Set(expected.keys), "\(module): workbench inventory changed")
    for (id, field) in fields {
        let row = expected[id]!
        let name = "\(module).\(id)"
        let lower = Int(row[6])!, upper = Int(row[7])!
        precondition(String(describing: field.meaning) == row[3], "\(name): meaning")
        precondition(String(describing: field.unit) == row[4], "\(name): encoding")
        precondition(field.basis == row[5], "\(name): basis")
        precondition(field.bounds == Decimal(lower)...Decimal(upper), "\(name): bounds")
        let step = row[8] == "-" ? nil : Decimal(Int(row[8])!)
        precondition(field.step == step, "\(name): displayed step")
        for value in [lower, upper, 100, step == 100 ? 200 : 150] {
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
