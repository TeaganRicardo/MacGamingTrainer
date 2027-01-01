
import Foundation
let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let names = CommandLine.arguments.dropFirst(4)
struct Catalog: Decodable { let names: [String: [String: String]] }
let module = URL(fileURLWithPath: CommandLine.arguments[3]).deletingLastPathComponent()
let catalog = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: module.appendingPathComponent("data/save_catalog.json")))
let saves = HadesSaveProvider { id, language in catalog.names[id]?[language] }
let cases = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
var results = [[String: Any]]()
for path in cases {
    let home = root.appendingPathComponent(path)
    let files = names.map {
        SaveFile(key: SaveKey(rootID: "main", relativePath: $0), url: home.appendingPathComponent($0))
    }
    let provider: any SaveProvider = saves
    let snapshot = try provider.describeSnapshot(files: files, createdAt: CommandLine.arguments[2])
    results.append(["snapshot": snapshot as Any, "editor": HadesSaveProvider.editorFiles(files),
                    "members": try provider.resolve(roots: ["main": home], declared: files).map(\.relativePath)])
}
struct Manifest: Decodable { let saveManagement: SaveManagement }
let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf:
    URL(fileURLWithPath: CommandLine.arguments[3])))
let home = root.deletingLastPathComponent().appendingPathComponent("home")
let spec = manifest.saveManagement
var running = false
let service = try CoreSaveService(gameID: "hades", spec: spec, dataDirectory: home.appendingPathComponent("trainer"),
                                  home: home, provider: saves, running: { running })
let members = try service.resolve()
let original = try service.backup()
let initial = try service.manage(.list).observation!.snapshots
for member in members where member.key.relativePath != "activeProfile" {
    try Data(("changed:" + member.key.relativePath).utf8).write(to: member.url)
}
running = true
let live = try service.backup()
let restore = try service.manage(.restore(id: original.id, preserveCurrent: true))
let operation = restore.operation!
let previous = try service.snapshot(operation["previousSnapshotId"] as! String)
let backup: SaveObject = [
    "members": members.map(\.key.relativePath), "original": original.row,
    "initial": initial, "live": live.row, "restore": operation,
    "pending": restore.observation!.pendingRestore as Any? ?? NSNull(), "previous": previous.row,
]
FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: ["markers": results, "backup": backup]))
