import Foundation

struct HadesSaveProvider: SaveProvider {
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
        let directory = try file.directory()
        let source = try directory.openFile(file.url.lastPathComponent)
        let bytes = try source.read(upToCount: 72) ?? Data()
        try directory.verify()
        return Self.activeSlot(bytes)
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
        let timestamp = createdAt.prefix(16).replacingOccurrences(of: "T", with: " ")
        func label(_ name: String) -> [String: Any] {
            ["name": "\(timestamp) · \(name)", "details": [name]]
        }
        let primary = label(BackendFiles.localizedText("hades.worker.saveProvider.save.slot.0", "en", [String(describing: slot)]))
        return ["defaultName": primary["name"]!, "nameDetails": primary["details"]!,
                "localizedPresentation": ["zh-CN": label(BackendFiles.localizedText("hades.worker.saveProvider.save.slot.0", "zh-CN", [String(describing: slot)])), "en": primary]]
    }
}
