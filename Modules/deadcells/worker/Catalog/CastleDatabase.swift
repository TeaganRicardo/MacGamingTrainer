import Foundation

enum CastleDatabase {
    typealias Object = [String: Any]
    static func readSheets(_ data: Data) throws -> [String: [Object]] {
        let root: Any
        do { root = try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) }
        catch { throw DeadCellsCatalogError("Invalid Dead Cells CastleDB JSON.") }
        return try sheets(in: root)
    }

    private static func sheets(in root: Any) throws -> [String: [Object]] {
        guard let document = root as? Object else { throw DeadCellsCatalogError("Dead Cells CastleDB must be an object.") }
        guard let tables = document["sheets"] as? [Any] else { throw DeadCellsCatalogError("Dead Cells CastleDB has no sheets.") }
        var sheets = [String: [Object]]()
        for table in tables {
            guard let sheet = table as? Object, let name = sheet["name"] as? String,
                  let rows = sheet["lines"] as? [Object] else { throw DeadCellsCatalogError("Invalid Dead Cells CastleDB sheet.") }
            guard sheets[name] == nil else { throw DeadCellsCatalogError("Duplicate CastleDB sheet \(name).") }
            sheets[name] = rows
        }
        return sheets
    }
}
