import Foundation

let input = URL(fileURLWithPath: CommandLine.arguments[1])
do {
    let catalog: DeadCellsLiveCatalog
    if input.pathExtension == "pak" {
        catalog = try .read(input)
    } else {
        let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: input)) as! [String: Any]
        catalog = DeadCellsLiveCatalog(rows: raw["rows"] as! DeadCellsLiveCatalog.Rows,
                                       names: raw["names"] as! DeadCellsLiveCatalog.Languages)
    }
    FileHandle.standardOutput.write(try projection(catalog))
} catch {
    FileHandle.standardOutput.write(try JSONEncoder().encode(["error": String(describing: error)]))
}
