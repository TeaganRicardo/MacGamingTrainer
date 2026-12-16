import Foundation

extension DeadCellsLiveCatalog {
    static func read(_ archive: URL) throws -> Self {
        let pak = try DeadCellsPak(archive)
        let names = try DeadCellsLocalization.read(pak)
        let rows = try CastleDatabase.readSheets(pak.read("data.cdb"))
        return Self(rows: rows, names: names)
    }
}
