import Foundation

struct HadesSaveProvider: SaveProvider {
    /// The save catalog supplies the game's own region names.
    let regionName: (_ id: String, _ language: String) -> String?

    /// Only .sav members are editor documents. Other declared files stay in the backup.
    static func editorFiles(_ files: [SaveFile]) -> [[String: String]] {
        files.compactMap { editorFile($0.key) }
    }

    static func editorFile(_ key: SaveKey) -> [String: String]? {
        guard let match = key.relativePath.wholeMatch(of: #/(Profile[0-9]+)((?:[_\.][A-Za-z0-9_-]+)?)\.sav/#),
              match.2 != ".v" else { return nil }
        var row = key.identity
        row["profile"] = String(match.1)
        row["variant"] = String(match.2)
        return row
    }

    /// A recovery copy can outlive a run. Only the active slot's validation
    /// marker, strictly newer than its main save, selects that checkpoint.
    static func resumeSource(slot: String, rootID: String, files: [SaveFile]) -> SaveKey? {
        func member(_ suffix: String) -> SaveFile? {
            let key = SaveKey(rootID: rootID, relativePath: "Profile\(slot)" + suffix)
            return files.first { $0.key == key }
        }
        guard let main = member(".sav") else { return nil }
        guard let temp = member("_Temp.sav"), let marker = member(".v.sav") else { return main.key }
        guard let validation = try? saveStat(marker.url)?.saveModificationTime,
              let saved = try? saveStat(main.url)?.saveModificationTime else { return nil }
        return (validation.tv_sec, validation.tv_nsec) > (saved.tv_sec, saved.tv_nsec) ? temp.key : main.key
    }

    private func activeSlot(_ file: SaveFile) throws -> String? {
        Self.activeSlot(try start(of: file, count: 72))
    }

    /// A backup may hold a file of any size. Never load more of it than its name needs.
    private func start(of file: SaveFile, count: Int) throws -> Data {
        let directory = try file.directory()
        let source = try directory.openFile(file.url.lastPathComponent)
        let bytes = try source.read(upToCount: count) ?? Data()
        try directory.verify()
        return bytes
    }

    static func activeSlot(_ bytes: Data) -> String? {
        guard bytes.count >= 8, bytes.starts(with: "SGB1".utf8) else { return nil }
        let length = Int(UInt32(littleEndian: bytes.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self)
        }))
        guard (1...64).contains(length), bytes.count >= 8 + length,
              let name = String(data: bytes[8..<(8 + length)], encoding: .ascii),
              let match = name.wholeMatch(of: #/Profile([0-9]+)/#) else { return nil }
        return String(match.1)
    }

    func describeSnapshot(files: [SaveFile], createdAt: String) -> [String: Any]? {
        guard let active = files.first(where: { $0.key.relativePath == "activeProfile" }),
              let slot = try? activeSlot(active) else {
            return ["defaultName": NSNull(), "nameDetails": [String]()]
        }
        // Describe the save that the game would resume, read from the same captured copy.
        let header = Self.resumeSource(slot: slot, rootID: active.key.rootID, files: files)
            .flatMap { key in files.first { $0.key == key } }
            // One byte over the largest save is enough for the reader to refuse it.
            .flatMap { try? HadesSaveHeader.read(start(of: $0, count: HadesSaveHeader.fileLimit + 1)).header }
        let timestamp = saveDisplayTimestamp(createdAt)
        func label(_ language: String) -> [String: Any] {
            let save = BackendFiles.localizedText("hades.worker.saveProvider.save.slot.0", language, [slot])
            guard let header, let id = header.region, let region = regionName(id, language) else {
                return ["name": "\(timestamp) · \(save)", "details": [save]]
            }
            let escapes = BackendFiles.localizedText("hades.worker.saveProvider.escapes.0", language, [String(header.completedRuns)])
            let heat = BackendFiles.localizedText("hades.worker.saveProvider.heat.0", language, [String(header.activeShrinePoints)])
            return ["name": "\(timestamp) · \(escapes) · \(region)", "details": [escapes, region, heat, save]]
        }
        let primary = label("en")
        return ["defaultName": primary["name"]!, "nameDetails": primary["details"]!,
                "localizedPresentation": ["zh-CN": label("zh-CN"), "en": primary]]
    }
}
