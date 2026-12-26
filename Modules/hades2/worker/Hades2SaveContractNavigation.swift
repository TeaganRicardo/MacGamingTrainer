import Foundation

/// A Core route identifies a physical table in one pinned workspace baseline.
/// The Host never receives or reconstructs its typed Lua path.
struct Hades2SaveContractNavigation: Codable {
    let workspace: String
    let baseline: String
    let entryID: String

    var token: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try! encoder.encode(self).base64EncodedString()
    }

    static func resolve(_ raw: Any?, workspace: String, baseline: String, in file: Hades2SaveDocument,
                        browser: Hades2SaveAdvanced) throws -> (path: [Any], crumbs: [SaveObject]) {
        let language = browser.zh ? "zh-CN" : "en"
        var crumbs: [SaveObject] = [["title": BackendFiles.localizedText("hades2.saveEditor.workbench.section.advanced", language)]]
        guard let raw else { return ([], crumbs) }
        guard let token = raw as? String, let bytes = Data(base64Encoded: token),
              let route = try? JSONDecoder().decode(Self.self, from: bytes),
              route.workspace.utf8.elementsEqual(workspace.utf8), route.baseline.utf8.elementsEqual(baseline.utf8) else {
            throw Hades2SaveAdvanced.invalid
        }
        let source = try browser.resolve(route.entryID, original: file)
        guard source.row["childCount"] != nil, source.row["pathAmbiguous"] as? Bool == false,
              let path = source.row["path"] as? [Any] else { throw Hades2SaveAdvanced.invalid }
        let container = route.entryID.hasPrefix("save-container:")
        for index in source.path.indices {
            let key = source.path[index]
            let ancestor = browser.physical(Array(source.path.prefix(index)), source.indices[index], key, .null, false,
                                            container: container)["id"] as! String
            let row = try browser.resolve(ancestor, original: file).row
            crumbs.append(["title": row["name"]!, "navigation": Self(workspace: workspace, baseline: baseline, entryID: ancestor).token])
        }
        return (path, crumbs)
    }

    static func attach(_ raw: SaveObject, to row: inout SaveObject, workspace: String, baseline: String) {
        guard raw["childCount"] != nil, raw["pathAmbiguous"] as? Bool == false,
              let id = raw["id"] as? String, Hades2SaveTypedText.owns(id) else { return }
        row["navigation"] = Self(workspace: workspace, baseline: baseline, entryID: id).token
    }
}
