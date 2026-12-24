import Foundation

func emit(_ object: Any) {
    let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    print(String(decoding: data, as: UTF8.self))
}

let input = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))) as! [String: Any]
do {
    let catalog: DeadCellsLiveCatalog
    if let raw = input["catalog"] as? [String: Any] {
        catalog = DeadCellsLiveCatalog(rows: raw["rows"] as! DeadCellsLiveCatalog.Rows,
                                       names: raw["names"] as! DeadCellsLiveCatalog.Languages)
    } else {
        #if os(macOS)
        catalog = try DeadCellsLiveCatalog.read(URL(fileURLWithPath: input["pak"] as! String))
        #else
        fatalError("The portable fixture takes decoded CastleDB tables.")
        #endif
    }
    emit(projectObservation(input, catalog: catalog))
} catch {
    emit(["error": String(describing: error)])
}
