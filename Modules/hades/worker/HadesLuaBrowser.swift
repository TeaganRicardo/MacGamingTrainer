import Foundation

/// A read of one Core workspace baseline. A path indexes physical occurrences:
/// root, then 2*i for an entry key or 2*i+1 for its value. Never index by name.
struct HadesLuaBrowser {
    let codec: HadesSaveResources
    let document: HadesSaveDocument
    let generation: String
    let language: String

    var prefix: String { "p:\(generation):" }

    func resolve(_ id: String) throws -> (item: HadesLuaValue, path: [String], keys: [HadesLuaValue], tokens: [Int]) {
        let invalid = SaveFailure("save_editor_invalid", "hades.saveEditor.error.invalidTypedValue",
                                  "Missing or stale physical Lua occurrence.")
        guard id.hasPrefix(prefix) else { throw invalid }
        let path = id.dropFirst(prefix.count).split(separator: "/", maxSplits: 251, omittingEmptySubsequences: false)
        guard path.count <= 251 else { throw invalid }
        func index(_ field: Substring) throws -> Int {
            guard field.utf8.allSatisfy({ (48...57).contains($0) }), let position = Int(field) else { throw invalid }
            return position
        }
        let root = try index(path[0])
        guard document.values.indices.contains(root) else { throw invalid }
        var item = document.values[root]
        var ancestors = [prefix + String(root)]
        var keys = [HadesLuaValue](), tokens = [root]
        for component in path.dropFirst() {
            let token = try index(component)
            guard case .table(_, let entries) = item, entries.indices.contains(token / 2) else { throw invalid }
            let entry = entries[token / 2]
            keys.append(entry.key)
            tokens.append(token)
            item = token.isMultiple(of: 2) ? entry.key : entry.value
            ancestors.append(ancestors.last! + "/\(token)")
        }
        return (item, ancestors, keys, tokens)
    }

    static func physicalWarning(_ language: String) -> String {
        BackendFiles.localizedText("hades.worker.luaBrowser.the.complete.gameplay.impact.is.unknown.this.writes.the.selected", language)
    }

    // Even path tokens select keys, including table-valued keys that could
    // otherwise look like real GameState descendants.
    static func isGlobalValue(_ tokens: [Int]) -> Bool {
        tokens.first == 0 && tokens.dropFirst().allSatisfy { !$0.isMultiple(of: 2) }
    }

    func detail(_ id: String, full: Bool = true) throws -> SaveObject {
        let catalog = try HadesSaveCatalog.shared.get()
        if id.hasPrefix("h:") { return try headerRow(id, catalog: catalog) }
        let (item, path, keys, tokens) = try resolve(id)
        return try rawRow(item, path: path, keys: keys, tokens: tokens, full: full, catalog: catalog).row
    }
}
