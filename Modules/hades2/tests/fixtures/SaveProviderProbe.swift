import Foundation

func saveProvider() throws {
    let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let provider = Hades2SaveProvider { id, language in
        id == "Home" ? (language == "en" ? "The Crossroads" : "三岔路口") : nil
    }
    var results = [[String: Any]]()
    for path in try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() {
        let home = root.appendingPathComponent(path)
        var files = [SaveFile]()
        for id in try FileManager.default.contentsOfDirectory(atPath: home.path).sorted() {
            let folder = home.appendingPathComponent(id)
            for name in try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() {
                files.append(SaveFile(key: SaveKey(rootID: id, relativePath: name), url: folder.appendingPathComponent(name)))
            }
        }
        let key = Hades2SaveProvider.defaultSource(files)
        let snapshot = provider.describeSnapshot(files: files.filter { $0.key.rootID == "main" },
                                                 createdAt: CommandLine.arguments[2])
        results.append(["source": key?.identity as Any, "snapshot": snapshot as Any])
    }
    FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: results))
}
