
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import Foundation
import TrainerCore

// Fix only the staging suffix. File preparation, verification, exclusive
// publication and cleanup all run through the unmodified Swift implementation.
func mkdtemp(_ template: UnsafeMutablePointer<CChar>) -> UnsafeMutablePointer<CChar>? {
    precondition(CommandLine.arguments.last != "--nonfinite", "Nonfinite input reached the staging boundary")
    if ["--catalog", "--export", "--percent"].contains(CommandLine.arguments.last!) {
        #if canImport(Darwin)
        return Darwin.mkdtemp(template)
        #else
        return Glibc.mkdtemp(template)
        #endif
    }
    let pattern = String(cString: template)
    precondition(pattern.hasSuffix("XXXXXX"))
    let name = pattern.dropLast(6) + "Pinned"
    name.withCString { _ = strcpy(template, $0) }
    return mkdir(template, 0o700) == 0 ? template : nil
}

let args = CommandLine.arguments
let workshop = try DeadCellsWorkshop(rulesURL: URL(fileURLWithPath: args[1]))
if args.last == "--percent" {
    let params = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: args[2]))) as! [String: Any]
    let result = try workshop.catalog(params)
    let json = try JSONSerialization.data(withJSONObject: result.payload)
    let catalog = try JSONDecoder().decode(TrainerFileTransformCatalog.self, from: json)
    let draft = TrainerFileTransformDraft(toggles: params["toggles"] as? [String: Bool] ?? [:],
                                      numbers: params["draft"] as! [String: String])
    let report: [String: Any]
    if let changes = draft.changes(for: catalog) {
        let payload = changes.mapValues(\.payload)
        if let action = params["action"] as? String, action == "preview" || action == "export" {
            guard !payload.isEmpty else {
                FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: ["changes": payload]))
                exit(0)
            }
            // Exercise the actual product encoder and Worker token decoder:
            // JSONSerialization alone does not preserve real vs integer kinds.
            let request: [String: Any] = action == "preview"
                ? ["source": catalog.sourcePath, "preview": payload]
                : ["source": catalog.sourcePath, "changes": payload, "destination": params["destination"] as! String]
            let command = action == "preview" ? "workshop_catalog" : "export_workshop"
            let envelope = BackendRequest(id: "workshop-percent", command: command,
                                          params: try request.mapValues(BackendValue.init))
            let object = try TrainerJSON.request(with: envelope.encoded()) as! [String: Any]
            let wire = object["params"] as! [String: Any]
            do {
                let applied = try action == "preview" ? workshop.catalog(wire) : workshop.export(wire)
                report = applied.payload
            } catch let failure as WorkerFailure {
                report = ["failure": failure.fields]
            }
        } else if params["render"] as? Bool == true {
            let entries = catalog.rules.compactMap { rule -> (String, [String])? in
                guard case .percent(let percent) = rule.control,
                      case .number(let factor)? = changes[rule.id] else { return nil }
                return (rule.id, [percent.input.editable(factor), percent.input.display(factor)])
            }
            report = ["changes": payload, "formatted": Dictionary(uniqueKeysWithValues: entries)]
        } else {
            report = ["changes": payload]
        }
    } else {
        report = ["invalidDraft": true]
    }
    FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: report))
    exit(0)
}
// Only serialize the direct Workshop return value/error; the scheduled offline
// contract separately checks real request IDs and exactly-once dispatch.
if let operation = args.last, operation == "--catalog" || operation == "--export" {
    let file = URL(fileURLWithPath: args[2])
    let params = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
    let report: [String: Any]
    do {
        let actual = try operation == "--catalog" ? workshop.catalog(params) : workshop.export(params)
        report = ["payload": actual.payload, "target": actual.target]
    } catch let failure as WorkerFailure {
        report = ["failure": failure.fields]
    }
    FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: report))
    exit(0)
}
let nonfinite = args.last == "--nonfinite"
let changes: [String: Any] = nonfinite ? ["weaponDamage": Double.nan] : ["health": 2]
let response: [String: Any]
do {
    let result = try workshop.export(["source": args[2], "destination": args[3], "changes": changes])
    precondition(!nonfinite, "Accepted a nonfinite Workshop multiplier")
    response = ["result": result.payload]
} catch let failure as WorkerFailure {
    let expected = nonfinite ? "Invalid value for Workshop rule weaponDamage."
        : String(describing: POSIXError(.EEXIST) as NSError)
    guard failure.diagnostic == expected else {
        fatalError("Expected \(expected), got \(String(describing: failure.diagnostic))")
    }
    response = ["error": failure.fields]
}
FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: response))
